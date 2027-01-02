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

// an interface's operations put in after it was made: enumerable (Web IDL 3.7)
function shownin(o, props) {
	for (const k of Reflect.ownKeys(props))
		defineProperty(o, k, {value: props[k], writable: true, configurable: true, enumerable: true});
}
function constants(props, ...on) {	// (and its constants, which nothing changes)
	for (const o of on)
		for (const k in props)
			defineProperty(o, k, {value: props[k], enumerable: true});
}

// the interfaces' prototypes: an object with one is not a script's own
const IFACEPROTOS = new Set();
function globals(props) {
	for (const k of Reflect.ownKeys(props))	// (its operations and attributes enumerable, its interfaces not)
		defineProperty(G, k, {value: props[k], writable: true, configurable: true, enumerable: typeof k === 'string' && !/^([A-Z]|webkit[A-Z])/.test(k)});
	// (an interface's attributes and operations are enumerable, Web IDL 3.7)
	for (const k in props) {
		const C = props[k];
		if (typeof C !== 'function' || !C.prototype || !/^[A-Z]/.test(k))
			continue;
		IFACEPROTOS.add(C.prototype);
		N.shown(C.prototype, false);
		N.shown(C, true);
	}
}

function str(v) {
	return `${v}`;	// (a symbol is none: TypeError)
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

// (its instances inherit from Error.prototype, the interface from nothing: Web IDL 3.14)
// and each is an Error, whose own members are put on it here
class ExcOf extends function (e) { return e; } {
	#name;
	#message;
	constructor(e, name, message) {
		super(e);
		this.#name = name;
		this.#message = message;
	}
	static name(e) { return e.#name; }
	static message(e) { return e.#message; }
}
class DOMException {
	constructor(message = '', name = 'Error') {
		message = str(message);
		name = str(name);
		return new ExcOf(Reflect.construct(Error, [], new.target), name, message);
	}
	get name() { return ExcOf.name(this); }
	get message() { return ExcOf.message(this); }
	get code() { return EXCODES[ExcOf.name(this)] || 0; }
}
Object.setPrototypeOf(DOMException.prototype, Error.prototype);
defineProperty(DOMException.prototype, Symbol.toStringTag, {value: 'DOMException', configurable: true});
for (const k of ['name', 'message', 'code'])
	defineProperty(DOMException.prototype, k, {enumerable: true});

class QuotaExceededError extends DOMException {
	#quota = null;
	#requested = null;
	constructor(message = '', options = {}) {
		super(message, 'QuotaExceededError');
		const {quota, requested} = options ?? {};
		const amount = (v, k) => {
			if (v === undefined)
				return null;
			v = +v;
			if (!isFinite(v))
				throw new TypeError("Failed to construct 'QuotaExceededError': '" + k + "' is not a finite number.");
			if (v < 0)
				throw new RangeError("Failed to construct 'QuotaExceededError': '" + k + "' is negative.");
			return v;
		};
		this.#quota = amount(quota, 'quota');
		this.#requested = amount(requested, 'requested');
		if (this.#quota !== null && this.#requested !== null && this.#requested < this.#quota)
			throw new RangeError("Failed to construct 'QuotaExceededError': 'requested' is less than 'quota'.");
	}
	get quota() { return this.#quota; }
	get requested() { return this.#requested; }
}
for (const k of ['quota', 'requested'])
	defineProperty(QuotaExceededError.prototype, k, {enumerable: true});
defineProperty(QuotaExceededError, 'length', {value: 0, configurable: true});

// (each error's number, by the name it had when it was a constant)
for (const n of ['IndexSizeError', 'DOMStringSizeError', 'HierarchyRequestError', 'WrongDocumentError', 'InvalidCharacterError', 'NoDataAllowedError',
	'NoModificationAllowedError', 'NotFoundError', 'NotSupportedError', 'InUseAttributeError', 'InvalidStateError', 'SyntaxError', 'InvalidModificationError',
	'NamespaceError', 'InvalidAccessError', 'ValidationError', 'TypeMismatchError', 'SecurityError', 'NetworkError', 'AbortError', 'URLMismatchError',
	'QuotaExceededError', 'TimeoutError', 'InvalidNodeTypeError', 'DataCloneError'].entries())
	for (const o of [DOMException, DOMException.prototype])
		defineProperty(o, n[1] === 'DOMStringSizeError' ? 'DOMSTRING_SIZE_ERR' : n[1] === 'URLMismatchError' ? 'URL_MISMATCH_ERR' : n[1] === 'InUseAttributeError' ? 'INUSE_ATTRIBUTE_ERR' :
			n[1].slice(0, -5).replace(/([a-z])([A-Z])/g, '$1_$2').toUpperCase() + '_ERR', {value: n[0] + 1, enumerable: true});

function domerr(name, message) {
	return name === 'QuotaExceededError' ? new QuotaExceededError(message) : new DOMException(message, name);
}

// ---- events ----

const CANCELED = Symbol('canceled'), STOP = Symbol('stop'), STOPNOW = Symbol('stopnow'),
	DISPATCHING = Symbol('dispatching'), PASSIVE = Symbol('passive'), UNMADE = Symbol('unmade');	// (made by createEvent, and not initialized)

let trusted, untrusted;	// (ev): an event said to be, or not to be, the browser's own
// (each event's own property, as the standard has it, and the one getter: nothing but this file says what it answers)
let TRUSTED;

class Event {
	#trusted = false;
	static {
		trusted = (ev) => { ev.#trusted = true; return ev; };
		untrusted = (ev) => { ev.#trusted = false; };
		TRUSTED = {get: getter('isTrusted', function () {
			if (this === null || typeof this !== 'object' || !(#trusted in this))
				throw new TypeError('Illegal invocation');
			return this.#trusted;
		}).get, set: undefined, enumerable: true, configurable: false};
	}
	constructor(type, init = {}) {
		if (arguments.length === 0)
			throw new TypeError("Failed to construct 'Event': 1 argument required");
		if (init === null)
			init = {};
		hidden(this, {[CANCELED]: false, [STOP]: false, [STOPNOW]: false, [DISPATCHING]: false, [PASSIVE]: false});
		defineProperty(this, 'isTrusted', TRUSTED);
		hidden(this, {_type: str(type), _bubbles: !!init.bubbles, _cancelable: !!init.cancelable,
			_composed: !!init.composed, _target: null, _current: null, _phase: 0, _time: N.now(), _path: null});
	}
	// (what an event has, no other object does: that is asked, and no more)
	get type() { return this._type ?? nolist(); }
	get bubbles() { return this._bubbles ?? nolist(); }
	get cancelable() { return this._cancelable ?? nolist(); }
	get composed() { return this._composed ?? nolist(); }
	get target() { const t = this._target; return t === undefined ? nolist() : winof(t); }
	get srcElement() { const t = this._target; return t === undefined ? nolist() : winof(t); }
	get currentTarget() { const t = this._current; return t === undefined ? nolist() : winof(t); }
	get eventPhase() { return this._phase ?? nolist(); }
	get timeStamp() { return this._time ?? nolist(); }
	get pseudoTarget() { return pseudotarget(this); }
	get defaultPrevented() { return this[CANCELED] ?? nolist(); }
	get returnValue() { return !(this[CANCELED] ?? nolist()); }
	set returnValue(v) { if (!v) this.preventDefault(); }
	get cancelBubble() { return this[STOP] ?? nolist(); }
	set cancelBubble(v) { if (v) this.stopPropagation(); else this[STOP] ?? nolist(); }
	preventDefault() {
		if ((this._cancelable ?? nolist()) && !this[PASSIVE])
			this[CANCELED] = true;
	}
	stopPropagation() { this[STOP] ?? nolist(); this[STOP] = true; }
	stopImmediatePropagation() { this[STOP] ?? nolist(); this[STOP] = true; this[STOPNOW] = true; }
	composedPath() {	// (but for what is in a closed tree this listener is not in)
		if (this._path === undefined)
			nolist();
		const l = framesrun ? (this._path || []).map(winof) : this._path || [], at = this._current;
		if (!SHADOWS.length || !l.length)
			return l.slice();
		return l.filter((t) => {
			for (let r; isnode(t) && (r = W[treeroot(idof(t))]) instanceof ShadowRoot && !(isnode(at) && inclusiveshadow(r, at)); t = r._host)
				if (r._mode === 'closed')
					return false;
			return true;
		});
	}
	initEvent(type, bubbles = false, cancelable = false) {
		opneeds('initEvent', 'Event', 1, arguments.length);
		this._type ?? nolist();
		if (this[DISPATCHING])
			return;
		this[UNMADE] = this[STOP] = this[STOPNOW] = false;
		untrusted(this);
		this._type = str(type);
		this._bubbles = !!bubbles;
		this._cancelable = !!cancelable;
		this[CANCELED] = false;
	}
}
constants({NONE: 0, CAPTURING_PHASE: 1, AT_TARGET: 2, BUBBLING_PHASE: 3}, Event, Event.prototype);

// an interface of event with fields, each an attribute of its prototype;
// given as its default is: a flag, a number, a string, or anything
function evclass(name, parent, fields, check, also) {	// (check: of what it is made with; also: what else it keeps of that)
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
			if (also)
				also(this, init);
		}
	};
	for (const k of ks)
		defineProperty(C.prototype, k, Object.getOwnPropertyDescriptor({get [k]() {
			if (!this._f)
				throw new TypeError('Illegal invocation');
			const v = this._f[k];
			return k === 'relatedTarget' && isnode(v) ? retarget(v, this._current || document) : v;
		}}, k));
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
function strictops(C, lens = {}, promised = '', names = Object.getOwnPropertyNames(C.prototype)) {	// (lens: how many arguments each must have; promised: those that give a promise)
	const P = C.prototype, iter = Object.hasOwn(P, Symbol.iterator) ? P[Symbol.iterator] : null;
	for (const k of names) {
		const d = Object.getOwnPropertyDescriptor(P, k), f = d.value;
		if (typeof f !== 'function' || k[0] === '_' || k === 'constructor' || !d.configurable)
			continue;
		const later = promised.split(' ').includes(k);
		d.value = {[k](...a) {
			if (this === P || !(this instanceof C)) {
				if (later)
					return Promise.reject(new TypeError('Illegal invocation'));
				throw new TypeError('Illegal invocation');
			}
			return f.apply(this, a);
		}}[k];
		defineProperty(d.value, 'length', {value: Object.hasOwn(lens, k) ? lens[k] : f.length, configurable: true});
		defineProperty(P, k, d);
		if (f === iter)	// (the one function, by two names)
			defineProperty(P, Symbol.iterator, {value: d.value, writable: true, configurable: true});
	}
}
// (of those alone that would answer another's)
function ofitsown(C, names) {
	const P = C.prototype;
	for (const k of names.split(' ')) {
		const d = Object.getOwnPropertyDescriptor(P, k), g = d && d.get, s = d && d.set;
		if (!g)
			continue;
		const own = (o) => {
			if (o === P || !(o instanceof C))
				throw new TypeError('Illegal invocation');
		};
		d.get = getter(k, function () { own(this); return g.call(this); }).get;
		if (s)
			d.set = setter(k, function (v) { own(this); s.call(this, v); });
		defineProperty(P, k, d);
	}
}
function strict(C, n = 0, handlers = true) {	// (handlers: its on... are asked too; handlerprops's have asked)
	defineProperty(C, 'length', {value: n, configurable: true});
	if (INWORKER)	// (what is held so is a document's)
		return;
	const P = C.prototype;
	for (const k of Object.getOwnPropertyNames(P)) {
		const d = Object.getOwnPropertyDescriptor(P, k), g = d.get;
		if (!g || k[0] === '_' || !d.configurable || !handlers && k[0] === 'o' && k[1] === 'n')
			continue;
		const later = P[STRICTLATER] && P[STRICTLATER].includes(k);	// (a promise is given, that fails)
		// (made in one, as getter and setter do in two: there are thousands, in every realm)
		const checked = Object.getOwnPropertyDescriptor({get [k]() {
			if (this === P || !(this instanceof C)) {
				if (later)
					return Promise.reject(new TypeError('Illegal invocation'));
				if (C === Location && FRAMELOCS.has(this))	// (a frame's)
					return this[k];
				throw new TypeError('Illegal invocation');
			}
			return g.call(this);
		}}, k), s = d.set;
		d.get = checked.get;
		if (s)
			d.set = Object.getOwnPropertyDescriptor({set [k](v) {
				if (this === P || !(this instanceof C)) {
					if (C === Location && FRAMELOCS.has(this))
						return void (this[k] = v);
					throw new TypeError('Illegal invocation');
				}
				s.call(this, v);
			}}, k).set;
		defineProperty(P, k, d);
	}
}

const UIEvent = evclass('UIEvent', Event, {view: null, detail: 0, which: 0}, (init) => {
	if (init.view !== undefined && init.view !== null && init.view !== G && !FRAMEWINS.has(init.view))
		throw new TypeError("Failed to construct 'UIEvent': Failed to read the 'view' property from 'UIEventInit': Failed to convert value to 'Window'.");
});
// (of an event no script gave one: what Netscape's had for the button or the key)
defineProperty(UIEvent.prototype, 'which', getter('which', function () {
	if (!this._f)
		throw new TypeError('Illegal invocation');
	const f = this._f;
	if (this instanceof KeyboardEvent)
		return f.which || f.keyCode;
	return this instanceof MouseEvent ? this._type === 'mousemove' && !f.buttons ? 0 : f.button + 1 : f.which;
}));
defineProperty(UIEvent.prototype, 'pseudoTarget', getter('pseudoTarget', function () { return pseudotarget(this); }));
const KEYMODIFIERS = {modifierAltGraph: false, modifierCapsLock: false, modifierFn: false, modifierFnLock: false, modifierHyper: false, modifierNumLock: false,
	modifierScrollLock: false, modifierSuper: false, modifierSymbol: false, modifierSymbolLock: false};
const MOUSE = {screenX: 0, screenY: 0, clientX: 0, clientY: 0, pageX: 0, pageY: 0, offsetX: 0, offsetY: 0,
	x: 0, y: 0, ctrlKey: false, shiftKey: false, altKey: false, metaKey: false, button: 0, buttons: 0,
	relatedTarget: null, movementX: 0, movementY: 0, ...KEYMODIFIERS};
const totarget = (name) => (init) => {
	const t = init.relatedTarget;
	if (t !== undefined && t !== null && !(t instanceof EventTarget) && t !== G)
		throw new TypeError(`Failed to construct '${name}': Failed to read the 'relatedTarget' property from '${name}Init': Failed to convert value to 'EventTarget'.`);
};
const MouseEvent = evclass('MouseEvent', UIEvent, MOUSE, totarget('MouseEvent'));
const MODIFIERS = {Control: 'ctrlKey', Shift: 'shiftKey', Alt: 'altKey', Meta: 'metaKey'};
const modifierstate = (e, k) => { k = str(k); return !!e._f[Object.hasOwn(MODIFIERS, k) ? MODIFIERS[k] : 'modifier' + k]; };
const LAYERXY = (e, k) => {	// (from the nearest box about the target that has a place of its own)
	const t = e._target;
	let x = e._f[k === 'layerX' ? 'pageX' : 'pageY'];
	for (let n = t instanceof Element ? t : null; n; n = n.offsetParent)
		if (n !== document.body && getComputedStyle(n).position !== 'static') {
			const r = n.getBoundingClientRect();
			x -= k === 'layerX' ? r.left + G.scrollX : r.top + G.scrollY;
			break;
		}
	return Math.round(x);
};
// the init methods, of before events had constructors
const uiinit = (C, name, n, f) => {
	const m = {[name](...a) {
		strictly(this, C);
		opneeds(name, C.name, 1, a.length);
		if (this[DISPATCHING])
			return;
		const view = a[3];
		if (name !== 'initTextEvent' && name !== 'initCompositionEvent' && view !== undefined && view !== null && view !== G && !FRAMEWINS.has(view))
			throw new TypeError(`Failed to execute '${name}' on '${C.name}': parameter 4 is not of type 'Window'.`);
		this.initEvent(a[0], !!a[1], !!a[2]);
		this._f.view = view ?? null;
		f(this._f, a);
	}}[name];
	defineProperty(m, 'length', {value: n, configurable: true});
	defineProperty(C.prototype, name, {value: m, writable: true, enumerable: true, configurable: true});
};
uiinit(UIEvent, 'initUIEvent', 1, (f, a) => { f.detail = a[4] | 0; });
uiinit(MouseEvent, 'initMouseEvent', 1, (f, a) => {
	const n = (k) => +a[k] || 0, [clientX, clientY] = [n(7), n(8)];
	Object.assign(f, {detail: a[4] | 0, screenX: n(5), screenY: n(6), clientX, clientY, x: clientX, y: clientY, pageX: clientX, pageY: clientY,
		ctrlKey: !!a[9], altKey: !!a[10], shiftKey: !!a[11], metaKey: !!a[12], button: a[13] << 16 >> 16, relatedTarget: a[14] ?? null});
});
// (where it is, of the place in the window it was made with: only the browser's own say the rest)
// (a pixel's, but for a pointer event that is no click's)
const wholepx = (e, v) => e instanceof PointerEvent && !/^(click|auxclick|contextmenu)$/.test(e._type) ? v : Math.floor(v);
for (const [k, of, s] of [['screenX', 'screenX'], ['screenY', 'screenY'], ['clientX', 'clientX'], ['clientY', 'clientY'], ['x', 'clientX'], ['y', 'clientY'],
	['pageX', 'clientX', 'scrollX'], ['pageY', 'clientY', 'scrollY'], ['offsetX', 'clientX', 'scrollX'], ['offsetY', 'clientY', 'scrollY']])
	defineProperty(MouseEvent.prototype, k, getter(k, function () {
		if (!this._f)
			throw new TypeError('Illegal invocation');
		const v = wholepx(this, this._f[of]), t = this._target;
		if (k[0] === 'o' && t instanceof Element && connected(idof(t))) {	// (from its padding edge)
			const x = k === 'offsetX', b = (t instanceof SVGElement && t.ownerSVGElement || t).getBoundingClientRect();
			return wholepx(this, v - (x ? b.left : b.top) - ((x ? t.clientLeft : t.clientTop) || 0));
		}
		return s ? v + Math.floor(G[s]) : v;
	}));
class MODIFIED { getModifierState(keyArg) { strictly(this, MouseEvent); opneeds('getModifierState', 'MouseEvent', 1, arguments.length); return modifierstate(this, keyArg); } }
defineProperty(MouseEvent.prototype, 'getModifierState', {value: MODIFIED.prototype.getModifierState, writable: true, enumerable: true, configurable: true});
for (const k of ['layerX', 'layerY'])
	defineProperty(MouseEvent.prototype, k, getter(k, function () { return LAYERXY(this, k); }));
const pointers = (init, k) => {
	const l = init && init[k] !== undefined ? [...init[k]] : [];
	if (!l.every((e) => e instanceof PointerEvent))
		throw new TypeError(`Failed to construct 'PointerEvent': Failed to read the '${k}' property from 'PointerEventInit': Failed to convert value to 'PointerEvent'.`);
	return l;
};
const PointerEvent = evclass('PointerEvent', MouseEvent, {pointerId: 0, width: 1, height: 1, pressure: 0, tangentialPressure: 0,
	tiltX: undefined, tiltY: undefined, twist: 0, altitudeAngle: undefined, azimuthAngle: undefined, pointerType: '', isPrimary: false, persistentDeviceId: 0,
	coalescedEvents: undefined, predictedEvents: undefined}, (init) => { pointers(init, 'coalescedEvents'); pointers(init, 'predictedEvents'); });
// what the mouse goes from and to (Internet Explorer's, kept); a pointer's are none
for (const [k, of] of [['fromElement', true], ['toElement', false]])
	defineProperty(MouseEvent.prototype, k, getter(k, function () {
		if (!(this instanceof MouseEvent))
			throw illegal();
		if (this instanceof PointerEvent)
			return null;
		const t = /^mouse(out|leave)$/.test(this.type) === of ? this.target : this.relatedTarget;
		return t instanceof Node ? t : null;
	}));
delete PointerEvent.prototype.coalescedEvents;
delete PointerEvent.prototype.predictedEvents;
// a pen's lean, said either way (Pointer Events 3, 10.2)
const pentilt = (f) => {
	const n = (v) => +v || 0, t = f.tiltX !== undefined || f.tiltY !== undefined, a = f.altitudeAngle !== undefined || f.azimuthAngle !== undefined;
	const r = {tiltX: n(f.tiltX) | 0, tiltY: n(f.tiltY) | 0, altitudeAngle: a && f.altitudeAngle !== undefined ? n(f.altitudeAngle) : Math.PI / 2, azimuthAngle: n(f.azimuthAngle)};
	const d = Math.PI / 180;
	if (t && !a) {
		const [x, y] = [r.tiltX, r.tiltY], [tx, ty] = [Math.tan(x * d), Math.tan(y * d)];
		r.azimuthAngle = x === 0 ? y > 0 ? Math.PI / 2 : y < 0 ? 3 * Math.PI / 2 : 0 : y === 0 ? x < 0 ? Math.PI : 0 : Math.abs(x) === 90 || Math.abs(y) === 90 ? 0 : (Math.atan2(ty, tx) + 2 * Math.PI) % (2 * Math.PI);
		r.altitudeAngle = Math.abs(x) === 90 || Math.abs(y) === 90 ? 0 : x === 0 ? Math.PI / 2 - Math.abs(y * d) : y === 0 ? Math.PI / 2 - Math.abs(x * d) : Math.atan(1 / Math.sqrt(tx * tx + ty * ty));
	} else if (a && !t) {
		const [al, az] = [r.altitudeAngle, r.azimuthAngle], c = Math.cos(az), n = Math.sin(az), z = (v) => Math.abs(v) < 1e-12 ? 0 : v;
		if (al === 0)
			[r.tiltX, r.tiltY] = [Math.sign(z(c)) * 90, Math.sign(z(n)) * 90];
		else
			[r.tiltX, r.tiltY] = [c, n].map((v) => Math.round(Math.atan(v / Math.tan(al)) / d) || 0);
	}
	return r;
};
for (const k of ['tiltX', 'tiltY', 'altitudeAngle', 'azimuthAngle'])
	defineProperty(PointerEvent.prototype, k, getter(k, function () {
		if (!this._f)
			throw new TypeError('Illegal invocation');
		return (this._f.lean ||= pentilt(this._f))[k];
	}));
// (of one the browser made, itself: it tells of each move)
const pointerlist = (e, k) => {
	strictly(e, PointerEvent);
	const l = e._f[k];
	if (l !== undefined)
		return [...l];
	if (k !== 'coalescedEvents' || e._f.alone || !/^pointer(move|rawupdate)$/.test(e._type) || !e.isTrusted && !e._f.self)
		return [];
	const self = e._f.self ||= trusted(new PointerEvent(e._type, {...e._f, bubbles: false, cancelable: false, coalescedEvents: []}));
	if (e.isTrusted)	// (one sent again by a script keeps where it was first)
		self._target = e.target;
	return [self];
};
class POINTERLISTS {
	getCoalescedEvents() { return pointerlist(this, 'coalescedEvents'); }
	getPredictedEvents() { return pointerlist(this, 'predictedEvents'); }
}
for (const k of ['getCoalescedEvents', 'getPredictedEvents'])
	defineProperty(PointerEvent.prototype, k, {value: POINTERLISTS.prototype[k], writable: true, enumerable: true, configurable: true});
const WheelEvent = evclass('WheelEvent', MouseEvent, {deltaX: 0, deltaY: 0, deltaZ: 0, deltaMode: 0});
for (const o of [WheelEvent, WheelEvent.prototype])
	['PIXEL', 'LINE', 'PAGE'].forEach((k, n) => defineProperty(o, 'DOM_DELTA_' + k, {value: n, enumerable: true}));
const KeyboardEvent = evclass('KeyboardEvent', UIEvent, {key: '', code: '', location: 0, ctrlKey: false,
	shiftKey: false, altKey: false, metaKey: false, repeat: false, isComposing: false, charCode: 0,
	keyCode: 0, ...KEYMODIFIERS});
uiinit(KeyboardEvent, 'initKeyboardEvent', 1, (f, a) => {
	Object.assign(f, {detail: 0, key: a[4] === undefined ? '' : str(a[4]), location: a[5] >>> 0, ctrlKey: !!a[6], altKey: !!a[7], shiftKey: !!a[8], metaKey: !!a[9]});
});
class KEYMODIFIED { getModifierState(keyArg) { strictly(this, KeyboardEvent); opneeds('getModifierState', 'KeyboardEvent', 1, arguments.length); return modifierstate(this, keyArg); } }
defineProperty(KeyboardEvent.prototype, 'getModifierState', {value: KEYMODIFIED.prototype.getModifierState, writable: true, enumerable: true, configurable: true});
for (const [k, v] of [['DOM_KEY_LOCATION_STANDARD', 0], ['DOM_KEY_LOCATION_LEFT', 1], ['DOM_KEY_LOCATION_RIGHT', 2], ['DOM_KEY_LOCATION_NUMPAD', 3]])
	for (const o of [KeyboardEvent, KeyboardEvent.prototype])
		defineProperty(o, k, {value: v, enumerable: true});
const FocusEvent = evclass('FocusEvent', UIEvent, {relatedTarget: null}, totarget('FocusEvent'));
const TARGETS = new WeakMap();	// an input event to the ranges it is about
const InputEvent = evclass('InputEvent', UIEvent, {data: null, inputType: '', isComposing: false, dataTransfer: null}, undefined, (e, init) => {
	if (init.targetRanges !== undefined) {
		const l = Array.from(init.targetRanges);
		if (!l.every((r) => r instanceof StaticRange))
			throw new TypeError("Failed to construct 'InputEvent': Failed to read the 'targetRanges' property from 'InputEventInit': Failed to convert value to 'StaticRange'.");
		TARGETS.set(e, l);
	}
});
const CompositionEvent = evclass('CompositionEvent', UIEvent, {data: ''});
uiinit(CompositionEvent, 'initCompositionEvent', 1, (f, a) => { f.data = a[4] === undefined ? '' : str(a[4]); });
class TextEvent extends UIEvent {	// (made by createEvent, and by typing, alone)
	constructor(type, init) {
		if (type !== KEY)
			throw new TypeError('Illegal constructor');
		super('', init);
		this._f.data = init && init.data || '';
	}
	get data() { return strictly(this, TextEvent), this._f.data; }
}
uiinit(TextEvent, 'initTextEvent', 1, (f, a) => { f.data = a[4] === undefined ? 'undefined' : str(a[4]); });
// ---- touches (Touch Events) ----
//
// The interfaces; touch.js makes the events.
const TOUCH = {identifier: 0, target: null, screenX: 0, screenY: 0, clientX: 0, clientY: 0, pageX: 0, pageY: 0, radiusX: 0, radiusY: 0,
	rotationAngle: 0, force: 0, altitudeAngle: 0, azimuthAngle: 0, touchType: 'direct'};
class Touch {
	constructor(init) {
		opneeds('Touch', 'Touch', 1, arguments.length);
		init = dictof(init, 'The provided value');
		const f = {};
		for (const k of Object.keys(TOUCH).sort()) {
			let v = init[k];
			if (v === undefined) {
				if (k === 'identifier' || k === 'target')
					throw new TypeError(`Failed to construct 'Touch': Failed to read the '${k}' property from 'TouchInit': Required member is undefined.`);
				v = TOUCH[k];
			} else if (k === 'target') {
				if (!(v instanceof EventTarget) && v !== G)
					throw new TypeError("Failed to construct 'Touch': Failed to read the 'target' property from 'TouchInit': Failed to convert value to 'EventTarget'.");
			} else if (k === 'touchType') {
				if ((v = str(v)) !== 'direct' && v !== 'stylus')
					throw new TypeError(`Failed to construct 'Touch': The provided value '${v}' is not a valid enum value of type TouchType.`);
			} else {
				v = +v;
				if (k === 'identifier')
					v |= 0;
				else if (!Number.isFinite(v))
					throw new TypeError(`Failed to construct 'Touch': Failed to read the '${k}' property from 'TouchInit': The provided value is non-finite.`);
				else if (/^(radius|rotation|force|altitude|azimuth)/.test(k))
					v = Math.fround(v);
			}
			f[k] = v;
		}
		hidden(this, {_f: f});
	}
}
for (const k in TOUCH)
	defineProperty(Touch.prototype, k, getter(k, function () { return this._f[k]; }));
class TouchList {
	constructor(key, l) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_l: l});
		l.forEach((t, k) => defineProperty(this, k, {value: t, enumerable: true, configurable: true}));
	}
	get length() { return this._l.length; }
	item(index) { opneeds('item', 'TouchList', 1, arguments.length); return this._l[index >>> 0] || null; }
}
defineProperty(TouchList.prototype, Symbol.iterator, {value: Array.prototype.values, writable: true, configurable: true});
const TouchEvent = evclass('TouchEvent', UIEvent, {altKey: false, metaKey: false, ctrlKey: false, shiftKey: false, changedTouches: undefined, targetTouches: undefined, touches: undefined, ...KEYMODIFIERS});
for (const k of ['changedTouches', 'targetTouches', 'touches'])
	defineProperty(TouchEvent.prototype, k, getter(k, function () {
		let l = this._f[k];
		if (!(l instanceof TouchList))
			l = this._f[k] = new TouchList(KEY, l === undefined ? [] : [...l]);
		return SHADOWS.length && this._path ? touchesfrom(l, this._current) : l;
	}));
// the touches as a listener at at sees them: of the hosts of the shadow
// trees it is outside of (DOM 2.9's touch target lists)
function touchesfrom(l, at) {
	const to = l._l.map((t) => retarget(t._f.target, at));
	if (to.every((t, k) => t === l._l[k]._f.target))
		return l;
	const seen = l._seen || (hidden(l, {_seen: []}), l._seen);
	let s = seen.find((s) => s.to.every((t, k) => t === to[k]));
	if (!s)
		seen.push(s = {to, l: new TouchList(KEY, l._l.map((t, k) => t._f.target === to[k] ? t : new Touch({...t._f, target: to[k]})))});
	return s.l;
}
const CustomEvent = evclass('CustomEvent', Event, {detail: null});
hidden(CustomEvent.prototype, {initCustomEvent(type, b, c, d) { opneeds('initCustomEvent', 'CustomEvent', 1, arguments.length); if (this[DISPATCHING]) return; this.initEvent(type, b, c); this._f.detail = d === undefined ? null : d; }});
const ErrorEvent = evclass('ErrorEvent', Event, {message: '', filename: '', lineno: 0, colno: 0, error: undefined});
const MessageEvent = evclass('MessageEvent', Event, {data: null, origin: '', lastEventId: '', source: null, ports: undefined}, (init) => {
	if (init.ports !== undefined && (!isobj(init.ports) || typeof init.ports[Symbol.iterator] !== 'function'))
		throw new TypeError("Failed to construct 'MessageEvent': Failed to read the 'ports' property from 'MessageEventInit': The provided value cannot be converted to a sequence.");
});
defineProperty(MessageEvent.prototype, 'ports', getter('ports', function () {
	const f = this._f, l = f.ports;
	return Object.isFrozen(l) ? l : f.ports = Object.freeze(l === undefined ? [] : [...l]);
}));
defineProperty(MessageEvent.prototype, 'initMessageEvent', {value: {initMessageEvent(type, bubbles = false, cancelable = false, data = null, origin = '', lastEventId = '', source = null, ports = []) {
	strictly(this, MessageEvent);
	opneeds('initMessageEvent', 'MessageEvent', 1, arguments.length);
	if (!isobj(ports) || typeof ports[Symbol.iterator] !== 'function')
		throw new TypeError("Failed to execute 'initMessageEvent' on 'MessageEvent': The provided value cannot be converted to a sequence.");
	if (this[DISPATCHING])
		return;
	this.initEvent(type, bubbles, cancelable);
	Object.assign(this._f, {data, origin: str(origin), lastEventId: str(lastEventId), source, ports: Object.freeze([...ports])});
}}.initMessageEvent, writable: true, enumerable: true, configurable: true});
defineProperty(MessageEvent.prototype.initMessageEvent, 'length', {value: 1, configurable: true});
const PageRevealEvent = evclass('PageRevealEvent', Event, {viewTransition: null});
const PageSwapEvent = evclass('PageSwapEvent', Event, {activation: null, viewTransition: null});
const PageTransitionEvent = evclass('PageTransitionEvent', Event, {persisted: false});
const PopStateEvent = evclass('PopStateEvent', Event, {state: null, hasUAVisualTransition: false});
const HashChangeEvent = evclass('HashChangeEvent', Event, {oldURL: '', newURL: ''});
const ProgressEvent = evclass('ProgressEvent', Event, {lengthComputable: false, loaded: 0, total: 0});
const SubmitEvent = evclass('SubmitEvent', Event, {submitter: null}, (init) => {
	if (init.submitter !== undefined && init.submitter !== null && !(init.submitter instanceof HTMLElement))
		throw new TypeError("Failed to construct 'SubmitEvent': Failed to read the 'submitter' property from 'SubmitEventInit': Failed to convert value to 'HTMLElement'.");
});
const SnapEvent = evclass('SnapEvent', Event, {snapTargetBlock: null, snapTargetInline: null});
const DeviceMotionEvent = evclass('DeviceMotionEvent', Event, {acceleration: null, accelerationIncludingGravity: null, rotationRate: null, interval: 0});
const DeviceOrientationEvent = evclass('DeviceOrientationEvent', Event, {alpha: null, beta: null, gamma: null, absolute: false});
const elapsed = (init) => {
	if (init.elapsedTime !== undefined && !Number.isFinite(+init.elapsedTime))
		throw new TypeError("Failed to read the 'elapsedTime' property: The provided double value is non-finite.");
};
const ContentVisibilityAutoStateChangeEvent = evclass('ContentVisibilityAutoStateChangeEvent', Event, {skipped: false});
const AnimationEvent = evclass('AnimationEvent', Event, {animationName: '', elapsedTime: 0, pseudoElement: '', animation: null}, elapsed);
const TransitionEvent = evclass('TransitionEvent', Event, {propertyName: '', elapsedTime: 0, pseudoElement: '', animation: null}, elapsed);
const StorageEvent = evclass('StorageEvent', Event, {key: null, oldValue: null, newValue: null, url: '', storageArea: null}, (init) => {
	if (init.storageArea !== undefined && init.storageArea !== null && !(init.storageArea instanceof Storage))
		throw new TypeError("Failed to construct 'StorageEvent': Failed to read the 'storageArea' property from 'StorageEventInit': Failed to convert value to 'Storage'.");
	for (const k of ['key', 'oldValue', 'newValue'])
		if (init[k] !== undefined && init[k] !== null)
			str(init[k]);
});
defineProperty(StorageEvent.prototype, 'initStorageEvent', {value: {initStorageEvent(type, bubbles = false, cancelable = false, key = null, oldValue = null, newValue = null, url = '', storageArea = null) {
	strictly(this, StorageEvent);
	opneeds('initStorageEvent', 'StorageEvent', 1, arguments.length);
	if (this[DISPATCHING])
		return;
	const s = (v) => v === null ? null : str(v);
	this.initEvent(type, !!bubbles, !!cancelable);
	Object.assign(this._f, {key: s(key), oldValue: s(oldValue), newValue: s(newValue), url: str(url), storageArea});
}}.initStorageEvent, writable: true, enumerable: true, configurable: true});
const CloseEvent = evclass('CloseEvent', Event, {wasClean: false, code: 0, reason: ''});
const PromiseRejectionEvent = evclass('PromiseRejectionEvent', Event, {promise: null, reason: undefined}, (init) => {
	if (!isobj(init.promise))
		throw new TypeError("Failed to construct 'PromiseRejectionEvent': Failed to read the 'promise' property from 'PromiseRejectionEventInit': Required member is undefined.");
});
defineProperty(PromiseRejectionEvent, 'length', {value: 2, configurable: true});
const BeforeUnloadEvent = evclass('BeforeUnloadEvent', Event, {});
defineProperty(BeforeUnloadEvent, 'length', {value: 0, configurable: true});
{	// (what it said is a string of its own, not whether it was cancelled)
	const said = new WeakMap(), mine = (e) => { if (!isobj(e) || !(e instanceof BeforeUnloadEvent) || e === BeforeUnloadEvent.prototype) throw new TypeError('Illegal invocation'); return e; };
	defineProperty(BeforeUnloadEvent.prototype, 'returnValue', {get: getter('returnValue', function () { return said.get(mine(this)) ?? ''; }).get,
		set: setter('returnValue', function (v) { said.set(mine(this), str(v)); }), enumerable: true, configurable: true});
}
const SecurityPolicyViolationEvent = evclass('SecurityPolicyViolationEvent', Event, {documentURI: '', referrer: '', blockedURI: '', violatedDirective: '', effectiveDirective: '',
	originalPolicy: '', sourceFile: '', sample: '', disposition: 'enforce', statusCode: 0, lineNumber: 0, columnNumber: 0});

// a key for each callback, captured or not: a list of listeners knows
// whether it has one with a Set, not a walk
const CAPKEYS = new WeakMap(), BUBKEYS = new WeakMap();

// listeners: target -> Map(type -> [{callback, capture, once, passive}])
const LISTENERS = new WeakMap();
let hasframed = false;	// a frame has shown a document of the page's scripts
const MADEFOR = new WeakMap();	// what is no node that a frame's script made -> what hears for its window
// handler properties (onclick ...): target -> Map(type -> function)
const HANDLERS = new WeakMap();
const MQLS = new Set();	// the media query lists whose changes are listened for, in the order they were made

const PASSIVES = new Set(['touchstart', 'touchmove', 'wheel', 'mousewheel']);
let wheels = 0;	// what the browser has been told: it asks before it scrolls, if a listener may not have it
let rawheard = false;	// something hears of pointerrawupdate
function hearswheel(passive) {
	const w = wheels | (passive ? 1 : 3);
	if (w !== wheels && !INWORKER)
		N.computed(1, '\0wheels ' + (wheels = w));
}
const maytakewheel = (i) => {	// whether anything that hears one at node i may keep it from scrolling
	for (let t = wrap(i); t; t = t === G ? null : t === document ? G : t instanceof ShadowRoot ? t._host : wrap(N.parent(idof(t))))
		for (const type of ['wheel', 'mousewheel']) {
			const l = LISTENERS.get(t)?.get(type);
			if (l && l.some((e) => !e.handler && !e.passive) || handlerof(t, type) && t !== G && t !== document && t !== document.documentElement && t !== document.body)
				return true;
		}
	return false;
};
function listenopts(o, adding = false) {
	if (typeof o === 'boolean' || o === undefined || o === null)
		return {capture: !!o, once: false, passive: false, signal: null};
	if (!isobj(o))
		return {capture: !!o, once: false, passive: false, signal: null};
	const capture = !!o.capture;
	if (!adding)
		return {capture};
	const once = !!o.once, passive = o.passive, signal = o.signal;
	if (signal !== undefined && !(signal instanceof AbortSignal))
		throw new TypeError("Failed to execute 'addEventListener' on 'EventTarget': Failed to read the 'signal' property from 'AddEventListenerOptions': Failed to convert value to 'AbortSignal'.");
	return {capture, once, passive: !!passive, said: passive !== undefined, signal: signal || null};
}

let FORMCLASS = null;
class EventTarget {
	constructor() {
		if (new.target === FORMCLASS && FORMCLASS !== null) {	// (what is private in a form is its proxy's)
			const h = new FormNames();
			return h.me = new Proxy(this, h);
		}
		if (framesrun && !isnode(this)) {
			const r = running();
			r && MADEFOR.set(this, r.heard);
		}
	}
	addEventListener(type, callback, options = undefined) {
		if (arguments.length < 2) opneeds('addEventListener', 'EventTarget', 2, arguments.length);
		if (this !== undefined && this !== null && this !== G && !(this instanceof EventTarget) && !LISTENERS.has(this) && !FRAMEWINS.has(this))
			throw new TypeError('Illegal invocation');
		const o = listenopts(options, true);
		if (callback === null || callback === undefined)
			return;
		if (o.signal && o.signal.aborted)
			return;
		const t = this === undefined || this === null ? G : this;
		if (hasframed && t instanceof FrameHeard && str(type) === 'resize')
			framesized(t._rec);
		let m = LISTENERS.get(t);
		if (!m)
			LISTENERS.set(t, m = new Map());
		type = str(type);
		if (type === 'pointerrawupdate')
			rawheard = true;
		if (type === 'slotchange')
			hearsslots();
		if (type === 'change' && t instanceof MediaQueryList)
			mediaheard(t);
		if (PASSIVES.has(type)) {	// (one on the window or what fills it is passive unless said not to be: DOM 2.6)
			if (!o.said && !INWORKER && (t === G || t === document || t === document.documentElement || t === document.body))
				o.passive = true;
			if (type === 'wheel' || type === 'mousewheel')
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
	removeEventListener(type, callback, options = undefined) {
		if (arguments.length < 2) opneeds('removeEventListener', 'EventTarget', 2, arguments.length);
		const t = this === undefined || this === null ? G : this;
		if (t !== G && (t === EventTarget.prototype || !(t instanceof EventTarget)))
			throw new TypeError('Illegal invocation');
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
		if (ev[UNMADE])
			throw domerr('InvalidStateError', "Failed to execute 'dispatchEvent' on 'EventTarget': The event provided is uninitialized.");
		untrusted(ev);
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
const UPS = Symbol();	// an event's: what is above its target, a database's (idb.js)
let THREW = false;	// a listener of the last event threw
function eventpath(target, ev) {
	if (ev[UPS])	// (a database's: its transaction and connection, idb.js)
		return [target, ...ev[UPS]];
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
		else if (framesrun && ev._type !== 'load') {
			const r = path[path.length - 1]._frame;
			if (r && r.env)
				path.push(r.heard);
		}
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
	if (ismanual(sr)) {
		const s = MANUALSLOT.get(i);
		return s && W[treeroot(s)] === sr ? wrap(s) : null;
	}
	const s = slotnamed(sr, k === ELEMENT ? N.attr(i, 'slot') || '' : '');
	return s ? wrap(s) : null;
}
function slotnamed(sr, name) {	// the slot of a name in a shadow tree, the first
	for (const s of N.descendants(idof(sr), 'name', 'slot'))
		if ((N.attr(s, 'name') || '') === name)
			return s;
	return 0;
}

// the nodes slot s (a node index) is assigned (DOM §4.2.2.3): its host's
// children that name it, if it is the first slot of that name in its tree;
// flatten: slots among them replaced by theirs, and with none, s's own
// children so
function slotted(s, flatten) {
	const sr = W[treeroot(s)];
	let r = [];
	if (sr instanceof ShadowRoot && ismanual(sr)) {
		const h = idof(sr._host);
		r = (MANUALNODES.get(s) || []).filter((n) => N.parent(n) === h);
	} else if (sr instanceof ShadowRoot) {
		const name = N.attr(s, 'name') || '';
		if (slotnamed(sr, name) === s)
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

// slotchange (DOM §4.2.2.5): a slot whose assigned nodes a change has
// changed is signalled, and told once the mutation observers have been.
// Nothing is looked at until something listens for one.
let slotheard = false;
const SLOTSEEN = new Map();	// slot -> its assigned nodes when last looked at
const SIGNALLED = new Set();	// slots to tell
const MANUALSLOT = new Map(), MANUALNODES = new Map();	// what slot.assign() gave: a node's slot, a slot's nodes
const ismanual = (sr) => sr._slots === 'manual';
function hearsslots() {
	if (slotheard)
		return;
	slotheard = true;
	for (const sr of SHADOWS)
		for (const x of N.descendants(idof(sr), 'name', 'slot'))
			SLOTSEEN.set(x, slotted(x, false).join());
}
function signalslot(x) {
	if (!slotheard)
		return;
	SIGNALLED.add(x);
	if (!mopending) {
		mopending = true;
		queueMicrotask(deliver);
	}
}
function reslot(sr, gone) {	// the slots of a shadow tree, and those gone from it, whose nodes are others now
	for (const x of [...N.descendants(idof(sr), 'name', 'slot'), ...gone]) {
		const v = slotted(x, false).join();
		if ((SLOTSEEN.get(x) || '') !== v) {
			SLOTSEEN.set(x, v);
			signalslot(x);
		}
	}
}
const slotsin = (l) => l.flatMap((n) => N.kind(n) !== ELEMENT ? [] : N.name(n) === 'slot' && N.ns(n) === 0 ? [n, ...N.descendants(n, 'name', 'slot')] : N.descendants(n, 'name', 'slot'));
function slotwatch(i, type, f) {
	if (!slotheard || type === 'characterData')
		return;
	const w = W[i];
	if (type === 'attributes') {
		if (f.name === 'slot') {
			const p = N.parent(i), sr = p && W[p] && W[p]._shadowroot;
			if (sr instanceof ShadowRoot && !ismanual(sr))
				reslot(sr, []);
		} else if (f.name === 'name' && N.name(i) === 'slot' && N.ns(i) === 0) {
			const r = W[treeroot(i)];
			if (r instanceof ShadowRoot && !ismanual(r))
				reslot(r, []);
		}
		return;
	}
	const added = f.added || [], out = f.removed || [], sr = w && w._shadowroot;
	if (sr instanceof ShadowRoot)	// a host's children
		for (const n of [...added, ...out]) {
			const k = N.kind(n);
			if (k !== ELEMENT && k !== TEXT)
				continue;
			let x = 0;
			if (ismanual(sr)) {
				x = MANUALSLOT.get(n) || 0;
				if (x && W[treeroot(x)] !== sr)
					x = 0;
			} else
				x = slotnamed(sr, k === ELEMENT ? N.attr(n, 'slot') || '' : '');
			if (x)
				signalslot(x);
		}
	const slots = slotsin(added), gone = slotsin(out), isslot = N.kind(i) === ELEMENT && N.name(i) === 'slot' && N.ns(i) === 0;
	if (!slots.length && !gone.length && !isslot)
		return;
	const r = W[treeroot(i)];
	if (!(r instanceof ShadowRoot))
		return;
	if (slots.length || gone.length)
		reslot(r, gone);
	if (isslot && !slotted(i, false).length)	// (what it shows with nothing assigned to it)
		signalslot(i);
}
function tellslots() {
	const l = [...SIGNALLED];
	SIGNALLED.clear();
	for (const x of l)
		SLOTSEEN.set(x, slotted(x, false).join());
	return l;
}
// what slot.assign() gives slot x: its nodes, those alone
function assignslot(x, nodes) {
	const was = MANUALNODES.get(x) || [], old = new Map(), now = [...new Set(nodes)];
	const shown = (s) => { if (slotheard && !old.has(s)) old.set(s, slotted(s, false).join()); };
	shown(x);
	for (const n of was)
		MANUALSLOT.delete(n);
	for (const n of now) {
		const s = MANUALSLOT.get(n);
		if (s && s !== x) {
			shown(s);
			const l = MANUALNODES.get(s).filter((m) => m !== n);
			MANUALNODES.set(s, l);
			N.setattr(s, '\0assigned', l.join(' '));
		}
		MANUALSLOT.set(n, x);
	}
	MANUALNODES.set(x, now);
	N.setattr(x, '\0assigned', now.join(' '));	// (the flat tree's, dom.b)
	const r = W[treeroot(x)];
	const order = r instanceof ShadowRoot ? N.descendants(idof(r), 'name', 'slot') : [];
	for (const [s, v] of [...old].sort((a, b) => order.indexOf(a[0]) - order.indexOf(b[0])))
		if (slotted(s, false).join() !== v)
			signalslot(s);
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

// (the names these had: heard by them if nothing at t hears the event by its own)
const PREFIXED = {__proto__: null, animationend: 'webkitAnimationEnd', animationiteration: 'webkitAnimationIteration', animationstart: 'webkitAnimationStart', transitionend: 'webkitTransitionEnd', wheel: 'mousewheel'};
const PREFIXEDHANDLER = {__proto__: null, webkitAnimationEnd: 'webkitanimationend', webkitAnimationIteration: 'webkitanimationiteration', webkitAnimationStart: 'webkitanimationstart', webkitTransitionEnd: 'webkittransitionend'};
function invoke(t, ev, phase) {
	const type = ev._type, was = currentEvent;
	currentEvent = SHADOWS.length && isnode(t) && W[treeroot(idof(t))] instanceof ShadowRoot ? undefined : ev;
	const old = PREFIXED[type], m = old && ev.isTrusted ? LISTENERS.get(t) : null;
	if (m !== null && !(m && m.get(type) && m.get(type).length || handlerof(t, type))) {
		ev._type = old;
		invoke1(t, ev, phase);
		ev._type = type;
	} else
		invoke1(t, ev, phase);
	currentEvent = was;
}
function handlerof(t, type) {
	type = PREFIXEDHANDLER[type] || type;
	const m = HANDLERS.get(t), h = m && m.has(type) ? m.get(type) : attrhandler(t, type);
	return typeof h === 'function' || isobj(h) ? h : null;
}
// whether t is of a frame that has gone, or of a page no longer there:
// nothing at it hears (DOM 2.9, inner invoke: not fully active)
function asleep(t) {
	let r;
	if (isnode(t)) {
		const d = docof(idof(t));
		r = d._of;
		if (r && r.doc !== d)
			return true;
	} else {
		const h = t instanceof FrameHeard ? t : MADEFOR.get(t);
		r = h && h._rec;
		if (r && r.heard !== h)
			return true;
	}
	return !!r && (!!r.gone || docof(r.el) !== document && asleep(docof(r.el)));
}
function invoke1(t, ev, phase) {
	if (hasframed && asleep(t))
		return;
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
			if (hasframed && asleep(t))
				return;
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
					e.callback.call(winof(t), ev);
				else if (e.callback) {
					const f = e.callback.handleEvent;
					if (typeof f !== 'function')
						throw new TypeError("Failed to execute 'handleEvent' on 'EventListener': The provided callback is not callable.");
					f.call(e.callback, ev);
				}
			} catch (x) {
				THREW = true;
				report(x, faultsof(t));
			}
			if (ev[UPS])
				idbdrain();	// (a database's: its transaction is active in the listener's microtasks)
			ev[PASSIVE] = false;
			if (ev[STOPNOW])
				return;
		}
	}
	if (!hdone)
		invokehandler(t, ev);
}
function invokehandler(t, ev) {
	const h = handlerof(t, ev._type);
	if (typeof h === 'function') {
		try {
			let r;
			const w = winof(t), win = t === G || w !== t;
			if (ev._type === 'error' && win && ev instanceof ErrorEvent)
				r = h.call(w, ev.message, ev.filename, ev.lineno, ev.colno, ev.error);
			else
				r = h.call(w, ev);
			if (ev._type === 'beforeunload') {	// (what it says is a string: HTML 8.1.8.1)
				if (ev instanceof BeforeUnloadEvent && r !== null && r !== undefined) {
					ev.preventDefault();
					ev.returnValue === '' && (ev.returnValue = r);
				}
			} else if (r === false || ev._type === 'error' && win && r === true)
				ev.preventDefault();
		} catch (x) {
			THREW = true;
			report(x, faultsof(t));
		}
		if (ev[UPS])
			idbdrain();
	}
}

function dispatch(target, ev) {
	const path = eventpath(target, ev);
	const hid = (n) => SHADOWS.length > 0 && isnode(n) && W[treeroot(idof(n))] instanceof ShadowRoot;
	const rel = ev._f && ev._f.relatedTarget || null;
	if (!path.length) {
		ev[STOP] = ev[STOPNOW] = false;
		if (hid(rel))
			ev._f.relatedTarget = null;
		return !ev[CANCELED];
	}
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
	let last = path.length - 1;	// (the furthest whose tree the target is in: what the event is of when all is done)
	while (last > 0 && !attarget[last])
		last--;
	const over = [retarget(target, path[last]), rel && retarget(rel, path[last])], hide = hid(over[0]) || hid(over[1]);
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
		ev._phase = 0;
		ev._current = null;
		ev[DISPATCHING] = ev[STOP] = ev[STOPNOW] = false;
		ev._path = null;
		ev._target = hide ? null : over[0];
		if (rel)
			ev._f.relatedTarget = hide ? null : over[1];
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
	if (ASTOUCH && type !== 'click' && (C === PointerEvent || C === MouseEvent && ASTOUCH.bare))	// (a finger's own pointer events have been told)
		return !ASTOUCH.bare;
	const ev = trusted(new C(type, C === PointerEvent ? {pointerId: 1, pointerType: 'mouse', isPrimary: true, pressure: init.buttons ? 0.5 : 0, ...init} : init || {}));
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
	'webkittransitionend', 'wheel', 'mousewheel'];	// (no ontouch*: as a desktop browser, where 'ontouchstart' in window is how pages tell a touch screen)
const WINDOWEVENTS = ['afterprint', 'beforeprint', 'beforeunload', 'hashchange', 'languagechange',
	'message', 'messageerror', 'offline', 'online', 'pagehide', 'pagereveal', 'pageshow', 'pageswap', 'popstate',
	'rejectionhandled', 'storage', 'unhandledrejection', 'unload'];
const WINDOWSTOO = ['blur', 'error', 'focus', 'load', 'resize', 'scroll'];	// (an element's too, but for the body: HTML 8.1.8.2)

// the handler for type at t set, or taken away: listeners there before
// it was are told first
function handlerset(t, type, was, is) {
	if (is)
		hearssnaps(type);
	if (is && type === 'pointerrawupdate')
		rawheard = true;
	if (is && type === 'slotchange')
		hearsslots();
	if ((type === 'wheel' || type === 'mousewheel') && is)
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
		return window ? o.ownerDocument !== document ? null : G : o;	// (a body's of no window's: nobody's)
	};
	const astray = (o) => proto === G ? o !== undefined && o !== null && o !== G && !FRAMEWINS.has(o) : !(o instanceof EventTarget) || o === proto;
	for (const t of names) {
		const k = 'on' + lower(t), lenient = (/^mouse(enter|leave)$/.test(t) || t === 'readystatechange' && !('send' in proto) && proto !== G);	// ([LegacyLenientThis])
		defineProperty(proto, k, Object.getOwnPropertyDescriptor({
			get [k]() {
				if (lenient && astray(this))
					return undefined;
				if (proto === G && this !== G && FRAMEWINS.has(this))	// (a frame's window's own, or not for the page to have)
					return this[k];
				const o = own(this);
				if (!o)
					return null;
				const m = HANDLERS.get(o);
				const h = m && m.has(t) ? m.get(t) : attrhandler(o, t);
				return h === undefined ? null : h;
			},
			set [k](f) {
				if (lenient && astray(this))
					return;
				if (proto === G && this !== G && FRAMEWINS.has(this))
					return void (this[k] = f);
				const o = own(this);
				if (!o)
					return;
				let m = HANDLERS.get(o);
				const was = m && m.has(t) ? m.get(t) !== null : hasattrhandler(o, t), is = isobj(f);
				if (!m)
					HANDLERS.set(o, m = new Map());
				m.set(t, is ? f : null);
				handlerset(o, t, was, is);
				if (t === 'paint')
					cwatch(o);
				if (t === 'change' && o instanceof MediaQueryList)
					mediaheard(o);
			}
		}, k));
	}
}

let HOSTCODE = false;	// what is compiled is not a string of a script's (trusted.js's hook)
// an inline handler's source made a function, scoped as a browser scopes it
function inlinehandler(el, name, src, windows) {	// (windows: an error's has the message's parts)
	const fr = framesrun && el && isnode(el) ? framewith(el) : null;	// (a frame's own page, of a server's, is not held to this one's policy)
	if (!(fr && fr.doc._served) && cspinline('script-src-attr', el && isnode(el) ? idof(el) : 0, src))
		return null;
	HOSTCODE = true;
	try {
		let f = `${name}(${windows && name === 'onerror' ? 'event, source, lineno, colno, error' : 'event'}) {\n${src}\n}`;
		// (its own name is no name in it: onload="onload()" calls the page's.  A method's is none)
		f = src.includes(name) ? `({${f}}).${name}` : 'function ' + f;
		const r = framesrun && el && isnode(el) ? framewith(el) : null, doc = r ? r.doc : document;
		if (!el)	// a window's, its body has the attribute for: the global scope alone (HTML 8.1.8.1)
			return new Function('return ' + f + ';')();
		const form = el instanceof Element && (N.name(idof(el)) === 'img' || /^(button|fieldset|input|object|output|select|textarea)$/.test(N.name(idof(el))) || el.constructor.formAssociated) ? wrap(formowner(idof(el))) : null;
		const with3 = 'with (document) with (form || {}) with (element) return ' + f + ';';
		if (r) {
			const [bad, v] = N.evalin(r.env, '(function (document, form, element) { ' + with3 + '\n})', doc.URL);
			if (bad)
				throw v;
			return v(doc, windows && N.name(idof(el)) === 'body' ? null : form, windows && N.name(idof(el)) === 'body' ? {} : el);
		}
		return new Function('document', 'form', 'element', with3)(document, form, el);
	} catch (x) {
		report(x);
		return null;
	} finally {
		HOSTCODE = false;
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
	get ownerDocument() { return isdoc(this) ? null : TEMPLATES.size && contentof(this.#i) ? templatedoc() : docof(this.#i); }
	get isConnected() { return connected(this.#i) || otherdocs !== 0 && isdoc(this.getRootNode({composed: true})); }
	get baseURI() {
		const d = isdoc(this) ? this : this.ownerDocument;
		if (!otherdocs || d === document)
			return pagebase();
		const b = N.descendants(idof(d), 'name', 'base').find((e) => N.ns(e) === 0 && N.attr(e, 'href') !== null);
		const back = d._over && /^about:/.test(d.URL) ? d._from : d.URL, u = b !== undefined ? docparse(N.attr(b, 'href'), back, b) : null;	// (HTML 2.4.3: an about:blank's are its maker's)
		return u ? serialize(u) : back;
	}
	hasChildNodes() { return N.first(this.#i) !== 0; }
	getRootNode(opts = undefined) {
		let i = this.#i;
		for (let p = N.parent(i); p; p = N.parent(p))
			i = p;
		const r = wrap(i);
		if (opts && opts.composed && isnode(r._host))
			return r._host.getRootNode(opts);
		return r;
	}
	contains(other) {
		if (!(this instanceof Node))
			nolist();
		if (arguments.length < 1) opneeds('contains', 'Node', 1, arguments.length);
		if (other === null || other === undefined)
			return false;
		const o = idof(other);
		for (let p = o; p; p = N.parent(p))
			if (p === this.#i)
				return true;
		return false;
	}
	isSameNode(other) { if (!(this instanceof Node)) nolist(); if (arguments.length < 1) opneeds('isSameNode', 'Node', 1, arguments.length); return this === other; }
	isEqualNode(other) {
		if (arguments.length < 1) opneeds('isEqualNode', 'Node', 1, arguments.length);
		if (!isnode(other))
			return false;
		const a = this.#i, b = idof(other);
		if (N.kind(a) !== N.kind(b) || N.kind(a) !== TEXT && !(N.kind(a) === COMMENT && N.name(a).charCodeAt(0) !== 63 && N.name(b).charCodeAt(0) !== 63) && N.name(a) !== N.name(b) || N.data(a) !== N.data(b))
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
		if (TEXTDEFAULTS.size && TEXTDEFAULTS.has(i) && !N.children(i, true).length)	// (what it holds is its value here: HTML 4.10.11's is the default)
			return TEXTDEFAULTS.get(i);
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
		if (TEXTDEFAULTS.size && TEXTDEFAULTS.has(i))	// (a textarea whose value has been set: its default)
			TEXTDEFAULTS.set(i, v);
		else
			textin(i, v);
	}
	appendChild(child) {
		if (child === undefined) opneeds('appendChild', 'Node', 1, arguments.length);
		return insertnode(this.#i, child, 0);
	}
	insertBefore(child, ref) {
		if (arguments.length < 2) opneeds('insertBefore', 'Node', 2, arguments.length);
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
		if (CUSTOM.size || CESCOPED.size)
			scriptless(this.#i) && !(FRAMEDOCS.has(docofid(this.#i)) && !inert(this.#i)) || cemade(c);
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
	lookupNamespaceURI(prefix) { if (arguments.length < 1) opneeds('lookupNamespaceURI', 'Node', 1, arguments.length); return nsofprefix(this.#i, prefix === undefined || prefix === null || prefix === '' ? null : str(prefix)); }
	lookupPrefix(ns) { if (arguments.length < 1) opneeds('lookupPrefix', 'Node', 1, arguments.length); return ns === undefined || ns === null || ns === '' ? null : prefixofns(this.#i, str(ns)); }
	isDefaultNamespace(ns) { if (arguments.length < 1) opneeds('isDefaultNamespace', 'Node', 1, arguments.length); return nsofprefix(this.#i, null) === (ns === undefined || ns === null || ns === '' ? null : str(ns)); }
}
const NODECONSTS = {ELEMENT_NODE: 1, ATTRIBUTE_NODE: 2, TEXT_NODE: 3, CDATA_SECTION_NODE: 4,
	ENTITY_REFERENCE_NODE: 5, ENTITY_NODE: 6, NOTATION_NODE: 12,
	PROCESSING_INSTRUCTION_NODE: 7, COMMENT_NODE: 8, DOCUMENT_NODE: 9, DOCUMENT_TYPE_NODE: 10,
	DOCUMENT_FRAGMENT_NODE: 11, DOCUMENT_POSITION_DISCONNECTED: 1, DOCUMENT_POSITION_PRECEDING: 2,
	DOCUMENT_POSITION_FOLLOWING: 4, DOCUMENT_POSITION_CONTAINS: 8, DOCUMENT_POSITION_CONTAINED_BY: 16,
	DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC: 32};
constants(NODECONSTS, Node, Node.prototype);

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
// and whether what a <noscript> there has is markup: not where a frame's scripts run
function noscripting(i) {
	return scriptless(i) && !(framesrun && !(TEMPLATES.size > 0 && (TEMPLATES.has(i) || CONTENTS.has(treeroot(i)))) && FRAMEDOCS.has(framedoc(i)) && framewith(wrap(i)));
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
	if (!CONNECTED.size)
		return;
	ceops++;
	try {
		for (const e of cewithin(n, '*'))
			if (CONNECTED.has(e)) {
				cecall(e, 'connectedMoveCallback', []);
				CEDEFS.get(e).face && cequeue(e, () => ceform(e));
			}
	} finally {
		cedone();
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
	// (whose it was, for what custom elements in it are told; a template's content is an inert document's)
	const doc0 = (CEDEFS.size || CEREG.size) && (otherdocs || TEMPLATES.size && contentof(c) && cewithin(c, '*').some((e) => CEDEFS.has(e))) ? wrap(c).ownerDocument : null;
	if (isfragment(c)) {
		nodes = N.children(c, false);
		const shown = CONNECTED.size && wrap(c) instanceof ShadowRoot;
		for (const n of nodes) {
			watchon(c, n);
			takeout(n);
			shown && ceouts(n);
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
			if (!movedwhole) {
				mirrorout(c, from);
				pickergone(c);
			}
			if (in0)
				removed(c, from, next);
			else if (!movedwhole)
				ceouts(c);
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
	if (doc0)
		for (const n of nodes)
			ceadopted(n, doc0, docof(n));
	if (old && !nodes.includes(old)) {
		mirrorout(old, parent);
		pickergone(old);
	}
	if (readystate === 'loading')	// (at the end too: the next goes after it, custom-highlight-painting-staticrange-004)
		for (const n of nodes)
			SCRIPTADDED.add(n);
	if (old && !nodes.length)
		mutated(parent, 'childList', {removed: [old], prev: was, next: before});
	if (gone)
		removed(old, parent, before);
	else if (old && !nodes.includes(old))
		ceouts(old);
	if (old && !nodes.includes(old))
		radiosin(old);
	if (nodes.length) {
		mutated(parent, 'childList', {removed: old ? [old] : [], added: nodes, prev: N.prev(nodes[0]), next: before});
		for (const n of nodes)	// (the parser's own do not come this way)
			radiosin(n);
		if (connected(parent))
			insertedall(nodes);
		else if (FRAMEDOCS.size && framedoc(parent)) {
			for (const n of nodes)
				for (const e of isframe(n) ? [n] : N.kind(n) === ELEMENT ? N.descendants(n, 'name', 'iframe') : [])
					if (N.ns(e) === 0 && framerec(e) && framesaid(e) === null)	// (one that says a page is told of when that comes: framecame)
						fire(wrap(e), 'load', {});
			nodes.forEach(framefetches);
			framescripts(nodes);
		}
		else if (N.name(parent) === 'video' || N.name(parent) === 'audio')
			for (const n of nodes)	// (one not in a page has its tracks and sources too)
				if (N.name(n) === 'track' || N.name(n) === 'source')
					mediachanged(n);
		if (otherdocs && (CEDEFS.size || CESCOPED.size) && !connected(parent) && ceindoc(parent))
			ceins(nodes);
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
	pickergone(c);
	if (was)
		removed(c, p, next);
	else {
		pictured(c, p, next);
		ceouts(c);
	}
}

let clearing = false;
function replaceall(parent, nodes, quiet = false) {	// (quiet: a page being written, whose custom elements are made when it is all there)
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
		mirrorout(c, parent), pickergone(c);
	if (readystate === 'loading')
		for (const n of nodes)
			SCRIPTADDED.add(n);
	if (old.length || nodes.length)
		mutated(parent, 'childList', {removed: old, added: nodes});
	[...nodes].reverse().forEach(radiosin);	// (the last of a group that is checked stays so)
	if (was) {
		for (const c of old)
			removed(c, parent, 0);
		for (const n of nodes)
			inserted(n);
	} else {
		old.forEach(ceouts);
		if (FRAMEDOCS.size && framedoc(parent)) {
			nodes.forEach(framefetches);
			framescripts(nodes);
		}
		if (otherdocs && (CEDEFS.size || CESCOPED.size) && nodes.length && !quiet && ceindoc(parent))
			ceins(nodes);
	}
}

// what of n, put in a frame's document, is sent for: each has its load
// or error event, as one put in the page has (inserted)
function framefetches(n) {
	if (N.kind(n) !== ELEMENT)
		return;
	for (const e of [n, ...N.descendants(n, 'name', 'img'), ...N.descendants(n, 'name', 'link'), ...N.descendants(n, 'name', 'style'), ...N.descendants(n, 'name', 'meta')]) {
		const name = N.name(e);
		if (name === 'img' && N.ns(e) === 0 || name === 'image' && N.ns(e) === 1)
			!IMGTOLD.has(e) && imgwait(e);
		else if (name === 'link' && N.ns(e) === 0)
			linkwait(e, true);
		else if (name === 'style')
			stylewait(e);
		else if (name === 'meta')
			refreshmeta(e);
	}
}

// replaceChildren: one change to parent, whatever is put in it
function replacekids(parent, list) {
	const f = nodesof(list, parent), c = idof(f), from = N.parent(c);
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
		const prev = viable(i, nodes, N.prev), f = nodesof(nodes, i);
		insertnode(p, f, prev ? N.next(prev) : N.first(p));
	},
	after(...nodes) {
		const i = idof(this), p = N.parent(i);
		if (!p)
			return;
		const next = viable(i, nodes, N.next);
		insertnode(p, nodesof(nodes, p), next);
	},
	replaceWith(...nodes) {
		const i = idof(this), p = N.parent(i);
		if (!p)
			return;
		const next = viable(i, nodes, N.next), f = nodesof(nodes, i);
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
const RANGES = [], SELECTIONS = new Map();	// (the selection of each document shown, by its node: selof)
function points(f, node) {
	const seen = new Set(RANGES);
	for (const s of SELECTIONS.values())
		s._live(seen, f, node);
	if (HIGHLIGHTS)
		for (const h of HIGHLIGHTS.values())
			for (const r of h)
				if (r instanceof Range)
					seen.add(r);
	for (const r of seen)
		r._move(f, node);
}
// the ranges that move with the tree, the selection's own too
function liveranges() {
	const l = new Set(RANGES);
	for (const s of SELECTIONS.values())
		s._live(l, (i, k) => k);
	return [...l];
}
const watched = () => RANGES.length !== 0 || SELECTIONS.size !== 0 && selected() || HIGHLIGHTS && HIGHLIGHTS.size !== 0;
// n is about to leave its parent: points in it are where it was
function takeout(n) {
	const f = focused || (typeof navfrom === 'number' ? navfrom : 0);
	if (f)
		for (let p = f; p; p = N.parent(p) || (W[p] instanceof ShadowRoot ? idof(W[p]._host) : 0))
			if (p === n) {
				navgone(n);
				break;
			}
	if (ITERATORS.length)
		itersin(n);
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
	if (SHEETS.size && !clearing)
		for (const [i, sh] of SHEETS)
			for (let p = i; p; p = N.parent(p))
				if (p === n) {
					if (sh._text === null)
						sh._load();
					unsheet(i);
					break;
				}
	N.remove(n);
}
function putin(p, n, before) {
	// (the set that applies is the first's that was put in: preferredset)
	if (sheetnames(n) && N.attr(1, '\0preferred') === null && !/(^|\s)alternate(\s|$)/i.test(N.attr(n, 'rel') || '') && connected(p) && !framedoc(p))
		N.setattr(1, '\0preferred', preferredset() || N.attr(n, 'title'));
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

function keptis(i, v) {
	CEIS.set(i, v);
	if (v !== null)
		N.setattr(i, '\0is', v);	// (for markup)
	else if (N.ns(i) === 0 && N.name(i).indexOf('-') < 0)
		N.setattr(i, '\0defined', '');	// (one of HTML's own, whatever its attribute comes to say)
}
function setattr(i, name, v) {
	const old = attrof(i, name);
	if (name === 'is' && !CEIS.has(i))	// (its is value is the one it was made with)
		keptis(i, old);
	if (STATES.has(name) && N.attr(i, '\u0000was-' + name) !== null)
		N.setattr(i, '\u0000was-' + name, '=' + v);
	else
		N.setattr(i, name, v);
	if (name === 'style' && CSPS.length && N.attr(i, '\0cssom') !== v && docof(i) === document)
		cspstyled('style-src-attr', i, v);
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
	if (name === 'is' && !CEIS.has(i))
		keptis(i, old);
	const of = name.charCodeAt(0) === 0 || NSATTRS ? keyparts(i, name) : null;
	parted(i, name);
	if (STATES.has(name) && N.attr(i, '\u0000was-' + name) !== null)
		N.setattr(i, '\u0000was-' + name, '');
	else
		N.delattr(i, name);
	if (NSATTRS)
		N.delattr(i, '\0pre ' + name);
	if (name === 'disabled' && N.name(i) === 'link' && N.ns(i) === 0)
		N.setattr(i, '\0enabled', '');	// (explicitly enabled, HTML 4.2.4: an alternate sheet too)
	if (LISTEDBY.has(name))
		ATTRGEN++;
	mutated(i, 'attributes', {name: of ? of[2] : name, ns: of && of[0], old});
	attrchanged(i, name, old, null, of);
}

function clone(i, deep) {
	const k = N.kind(i);
	const c = N.create(k, N.name(i), N.ns(i));
	if (CEREG.has(i))
		ceset(c, CEREG.get(i));
	if (CEIS.has(i))
		CEIS.set(c, CEIS.get(i));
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
	if (k === ELEMENT && N.attr(i, '\0nonce') !== null)
		N.setattr(c, '\0nonce', N.attr(i, '\0nonce'));
	if (k === ELEMENT && N.attr(i, '\0cssom') !== null)	// (a style a script gave it counts: csp.js)
		N.setattr(c, '\0cssom', N.attr(i, '\0cssom'));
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
		const to = wrap(c).attachShadow({mode: sr._mode, delegatesFocus: sr._delegates, clonable: true, serializable: sr._serial, slotAssignment: sr._slots || 'named', referenceTarget: sr.referenceTarget,
			customElementRegistry: cereg(idof(sr))?._at ? undefined : cereg(idof(sr))});
		to._nullkept = sr._nullkept;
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
// a select's options (HTML 4.10.7): none of an option's, an hr's, a
// datalist's or a select's in it, nor of an optgroup in another
function optsin(s) {
	return select(s, 'option', true).filter((o) => {
		let groups = 0;
		for (let p = N.parent(o); p !== s; p = N.parent(p)) {
			if (!p)
				return false;
			const n = N.ns(p) === 0 ? N.name(p) : '';
			if (n === 'option' || n === 'hr' || n === 'select' || n === 'datalist' || n === 'optgroup' && ++groups > 1)
				return false;
		}
		return true;
	});
}
function oneselected(s, n) {
	if (N.attr(s, 'multiple') !== null)
		return;
	const on = optsin(s).filter((o) => N.attr(o, 'selected') !== null);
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

// nodes put in together: a script among them runs with the frames after it
// not yet made (DOM's post-connection steps, in tree order)
function insertedall(nodes) {
	const was = FRAMESTOCOME;
	if ((nodes.length > 1 || N.first(nodes[0])) && nodes.some((n) => N.name(n) === 'script' || N.descendants(n, 'name', 'script').length)) {
		const l = nodes.flatMap((n) => isframe(n) ? [n] : [...N.descendants(n, 'name', 'iframe'), ...N.descendants(n, 'name', 'frame')]);
		if (l.length)
			FRAMESTOCOME = new Set(l);
	}
	try {
		for (const n of nodes)
			inserted(n);
	} finally {
		FRAMESTOCOME = was;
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
	const own = CUSTOM.size !== 0 || CESCOPED.size !== 0;
	ceops++;
	try {
	for (const e of els) {
		const name = N.name(e);
		if (FRAMESTOCOME !== null)
			FRAMESTOCOME.delete(e);
		if (name === 'meta')
			(cspmeta(e), refreshmeta(e));
		if (hidenonces)
			hidenonce(e);
		if (name === 'script' && scriptns(e))
			scriptinserted(e);
		else if ((name === 'img' && N.ns(e) === 0 || name === 'image' && N.ns(e) === 1 || name === 'input' && N.attr(e, 'src') !== null && lowtype(e) === 'image') && !loading)
			!IMGTOLD.has(e) && imgwait(e);	// (one that has been told of stays as it is where it is moved)
		else if (FRAMES.includes(name) && N.ns(e) === 0 && (!loading || e > parsedto && isframe(e)))
			loading ? framenow(e) : isframe(e) ? movedwhole && FRAMERECS.has(e) || framein(e) : framewait(e);
		else if ((name === 'video' || name === 'audio' || name === 'source' || name === 'track') && N.ns(e) === 0)
			mediachanged(e);
		else if (name === 'link' && N.ns(e) === 0 && (!loading || e > parsedto))	// (one the parser made: once the page is read)
			linkwait(e, true);
		else if (name === 'style' && !loading)
			stylewait(e);
		else if (name === 'use' && N.ns(e) === 1)
			usewait(e);
		else if (name === 'details' && N.ns(e) === 0)
			detailsin(e);
		else if ((name === 'option' && mirrors || name === 'selectedcontent') && N.ns(e) === 0)
			mirrorin(e, name);
		if (own && (name.indexOf('-') > 0 || ceextends && ceis(e) !== null) && N.ns(e) === 0 && !inert(e))
			cein(e);
		if (SHADOWS.length) {	// what its shadow tree holds has come in with it
			const sr = W[e] && W[e]._shadowroot;
			if (sr instanceof ShadowRoot)
				inserted(idof(sr));
		}
	}
	ceforms();
	} finally {
		cedone();
	}
}

function removed(n, p, next) {
	if (FINGERS.size)
		fingerless(n);
	if (over || overin)
		overgone(n, p);
	pictured(n, p, next);
	if (N.kind(n) !== ELEMENT && !isfragment(n))
		return;
	if (N.name(n) === 'track' && N.ns(n) === 0)
		trackout(n);
	const els = [n, ...N.descendants(n, 'name', '*')];
	if (FRAMERECS.size)
		for (const e of els)
			frameout(e);
	if (toplayers)
		for (const e of els)
			if (N.kind(e) === ELEMENT) {	// out of the top layer (HTML §4.11.4, §6.12)
				if (N.name(e) === 'dialog' && N.attr(e, '\0modal') !== null)
					N.delattr(e, '\0modal');
				if (popshowing(e))
					hidepopover(e, false, false, false, null, true);
			}
	if (CONNECTED.size || SHADOWS.length) {
		ceops++;
		try {
			for (const e of els) {
				ceout(e);
				const sr = W[e] && W[e]._shadowroot;
				if (sr instanceof ShadowRoot)
					removed(idof(sr));
			}
			ceforms();
		} finally {
			cedone();
		}
	}
	for (const i of VALUERANGES.size ? [...VALUERANGES.keys()] : [])
		if (i === n || els.includes(i))
			valuesgone(i);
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
		this.#f = f;	// (several observers' records share it)
	}
	#f;
	get type() { return this.#f.type; }
	get target() { return this.#f.target; }
	get addedNodes() { return this.#f.addedNodes; }
	get removedNodes() { return this.#f.removedNodes; }
	get previousSibling() { return this.#f.previousSibling; }
	get nextSibling() { return this.#f.nextSibling; }
	get attributeName() { return this.#f.attributeName; }
	get attributeNamespace() { return this.#f.attributeNamespace; }
	get oldValue() { return this.#f && RECORDOLD.has(this) ? RECORDOLD.get(this) : null; }
}
const RECORDOLD = new WeakMap();	// a record's old value, if its observer asked

// what is selected or highlighted has other texts in it: shown again once
// this task is done, as those nodes are the ones a picture is made from
let rangestold = false;
function retellranges() {
	if (rangestold)
		return;
	rangestold = true;
	Promise.resolve().then(() => {
		rangestold = false;
		if (!ctlshown)
			for (const s of SELECTIONS.values())
				if (s.rangeCount)
					s._show();
		if (HIGHLIGHTS && HIGHLIGHTS.size)
			highlighted();
	});
}
function mutated(i, type, f) {
	slotwatch(i, type, f);
	if (type !== 'attributes') {
		const st = type === 'characterData' ? N.parent(i) : i;
		if (st && N.kind(st) === ELEMENT && N.name(st) === 'style') {	// (its sheet is another now, HTML 4.2.6)
			unsheet(st);
			if (!loading && connected(st))
				stylewait(st);
		}
	}
	if (type === 'childList' && ctlsel.size && ctlsel.has(i) && N.name(i) === 'textarea' && !TEXTDEFAULTS.has(i))
		ctlsel.set(i, [0, 0, 'none']);	// (its value never set: it is what it holds)
	if (type === 'childList' && (SELECTIONS.size && selected() || HIGHLIGHTS && HIGHLIGHTS.size))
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
					attributeName: type === 'attributes' ? f.name : null, attributeNamespace: type === 'attributes' ? f.ns || null : null};
			let r = told.get(o.observer);
			if (!r) {
				told.set(o.observer, r = new MutationRecord(KEY, rec));
				o.observer._records.push(r);
			}
			if (type === 'attributes' && opt.attributeOldValue || type === 'characterData' && opt.characterDataOldValue)
				RECORDOLD.set(r, f.old);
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
	const l = [...TOTELL].sort((a, b) => a._seq - b._seq), slots = SIGNALLED.size ? tellslots() : [];
	TOTELL.clear();
	for (const mo of l) {
		unobserve((e) => e.of && e.observer === mo);
		if (mo._records.length === 0)
			continue;
		const recs = mo._records;
		mo._records = [];
		try { mo._callback.call(mo, recs, mo); } catch (x) { report(x); }
	}
	for (const x of slots)
		fire(wrap(x), 'slotchange', {bubbles: true});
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

const nolist = () => { throw new TypeError('Illegal invocation'); };
class NodeList {
	constructor(key, items) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		for (let k = 0; k < items.length; k++)
			defineProperty(this, k, {value: items[k], enumerable: true});
		hidden(this, {_n: items.length});
	}
	get length() { return this._n ?? nolist(); }
	item(k) { if (k === undefined) opneeds('item', 'NodeList', 1, arguments.length); k = k >>> 0; return k < (this._n ?? nolist()) ? this[k] : null; }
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
	get length() { return this._n ?? nolist(); }
	item(k) { if (k === undefined) opneeds('item', 'HTMLCollection', 1, arguments.length); k = k >>> 0; return k < (this._n ?? nolist()) ? this[k] : null; }
	namedItem(name) {
		if (name === undefined) opneeds('namedItem', 'HTMLCollection', 1, arguments.length);
		if (this._n === undefined) nolist();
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

// document.all (HTML 2.6.4.1): every element of a document, by number, or
// by id or (for some) name; called too; and undefined to a script that
// asks whether there is one
const ALLS = new WeakMap(), ALLOF = new WeakMap();
const NAMEDINALL = new Set('a button embed form frame frameset iframe img input map meta object select textarea'.split(' '));
const allnamed = (i, name) => N.ns(i) === 0 && NAMEDINALL.has(N.name(i)) && N.attr(i, 'name') === name || N.attr(i, 'id') === name;
class HTMLAllCollection {
	constructor() { throw new TypeError('Illegal constructor'); }
	get length() { return allids(this).length; }
	namedItem(name) { const a = allids(this); opneeds('namedItem', 'HTMLAllCollection', 1, arguments.length); return allbyname(a, ALLOF.get(this), str(name)); }
	item(nameOrIndex = undefined) { return allitem(this, nameOrIndex); }
}
const allids = (o) => { const d = ALLOF.get(o); if (!d) throw nobrand(); return N.descendants(idof(d), 'name', '*'); };
const allindex = (k) => /^(0|[1-9]\d{0,9})$/.test(k) && +k < 4294967295 ? +k : -1;
function allbyname(ids, d, name) {
	const l = name === '' ? [] : ids.filter((i) => allnamed(i, name));
	if (l.length < 2)
		return l.length ? wrap(l[0]) : null;
	const t = Object.create(HTMLCollection.prototype), h = new Live(() => N.descendants(idof(d), 'name', '*').filter((i) => allnamed(i, name)), byattrs, null), p = new Proxy(t, h);
	h.named = (n) => { const i = n === '' ? undefined : h.ids().find((x) => N.attr(x, 'id') === n || N.ns(x) === 0 && N.attr(x, 'name') === n); return i === undefined ? null : wrap(i); };
	LIVEOF.set(p, h);
	return p;
}
function allitem(o, k) {
	const a = allids(o);
	if (k === undefined)
		return null;
	k = str(k);
	const n = allindex(k);
	return n >= 0 ? wrap(a[n] || 0) : allbyname(a, ALLOF.get(o), k);
}
function allof(d) {
	let p = ALLS.get(d);
	if (p)
		return p.p;
	const f = () => {}, own = (k) => {
		if (typeof k !== 'string')
			return undefined;
		const n = allindex(k), a = allids(o);
		if (n >= 0)
			return n < a.length ? wrap(a[n]) : undefined;
		return k in HTMLAllCollection.prototype ? undefined : allbyname(a, d, k) ?? undefined;
	};
	delete f.length;
	delete f.name;
	Object.setPrototypeOf(f, HTMLAllCollection.prototype);
	const o = new Proxy(f, {
		apply(t, self, args) { return allitem(o, args[0]); },
		get(t, k, self) { const v = own(k); return v === undefined ? Reflect.get(t, k, self) : v; },
		has(t, k) { return own(k) !== undefined || Reflect.has(t, k); },
		set(t, k, v, self) { return typeof k === 'string' && allindex(k) >= 0 ? false : self === o ? Reflect.set(t, k, v) : Reflect.defineProperty(self, k, {value: v, writable: true, enumerable: true, configurable: true}); },
		defineProperty(t, k, d) { return typeof k === 'string' && (allindex(k) >= 0 || own(k) !== undefined) ? false : Reflect.defineProperty(t, k, d); },
		deleteProperty(t, k) { return own(k) !== undefined ? false : Reflect.deleteProperty(t, k); },
		ownKeys(t) {
			const a = allids(o), l = a.map((i, k) => String(k)), names = new Set();
			for (const i of a)
				for (const n of [N.attr(i, 'id'), N.ns(i) === 0 && NAMEDINALL.has(N.name(i)) ? N.attr(i, 'name') : null])
					if (n && allindex(n) < 0 && !(n in HTMLAllCollection.prototype))
						names.add(n);
			return l.concat([...names], Reflect.ownKeys(t).filter((k) => !names.has(k)));
		},
		getOwnPropertyDescriptor(t, k) {
			const v = own(k);
			return v === undefined ? Reflect.getOwnPropertyDescriptor(t, k) : {value: v, writable: false, enumerable: allindex(k) >= 0, configurable: true};
		},
		preventExtensions() { return false; },
	});
	N.htmldda(o);
	ALLOF.set(o, d);
	ALLS.set(d, {p: o});	// (in an object: it is false to every test)
	return o;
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
	item(k) { if (k === undefined) opneeds('item', 'DOMTokenList', 1, arguments.length); const t = this._fill(); k = k >>> 0; return k < t.length ? t[k] : null; }
	contains(s) { if (s === undefined) opneeds('contains', 'DOMTokenList', 1, arguments.length); return this._tokens().includes(str(s)); }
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
	toggle(s, force = undefined) {
		if (s === undefined) opneeds('toggle', 'DOMTokenList', 1, arguments.length);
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
		if (b === undefined) opneeds('replace', 'DOMTokenList', 2, arguments.length);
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
	toString() { return this.value; }
}

for (const k of ['forEach', 'entries', 'keys', 'values', Symbol.iterator])	// (Array's own: Web IDL 3.7.9)
	defineProperty(DOMTokenList.prototype, k, {value: Array.prototype[k], writable: true, enumerable: typeof k === 'string', configurable: true});

function token(s) {
	s = str(s);
	if (s === '')
		throw domerr('SyntaxError', 'The token provided must not be empty.');
	if (/[ \t\n\f\r]/.test(s))
		throw domerr('InvalidCharacterError', "The token provided ('" + s + "') contains HTML space characters, which are not valid in tokens.");
	return s;
}

class Attr extends Node {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super(key);
	}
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
		v = str(v);
		if (this._el)
			v = ttattr(this._el, this._local, this._ns, v);
		if (this._el)	// (a policy may have taken it off)
			setattr(this._el, this._key, v);
		else
			this._v = v;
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
	contains(n) { opneeds('contains', 'Node', 1, arguments.length); return n === this; }
	normalize() {}
	lookupNamespaceURI(p) { opneeds('lookupNamespaceURI', 'Node', 1, arguments.length); return this._el ? wrap(this._el).lookupNamespaceURI(p) : null; }
	lookupPrefix(ns) { opneeds('lookupPrefix', 'Node', 1, arguments.length); return this._el ? wrap(this._el).lookupPrefix(ns) : null; }
	isDefaultNamespace(ns) { opneeds('isDefaultNamespace', 'Node', 1, arguments.length); return this._el ? wrap(this._el).isDefaultNamespace(ns) : !ns; }
	cloneNode() {
		const a = looseattr(this.ownerDocument, this._ns, this._pre, this._local);
		a._v = this.value;
		return a;
	}
	isEqualNode(n) {
		opneeds('isEqualNode', 'Node', 1, arguments.length);
		return n instanceof AttrNode && n._ns === this._ns && n._local === this._local && n.value === this.value;
	}
	appendChild(n) { opneeds('appendChild', 'Node', 1, arguments.length); throw domerr('HierarchyRequestError', 'An attribute has no children.'); }
	insertBefore(n, ref) { opneeds('insertBefore', 'Node', 2, arguments.length); throw domerr('HierarchyRequestError', 'An attribute has no children.'); }
}
for (const k of ['name', 'localName', 'namespaceURI', 'prefix', 'specified', 'ownerElement', 'value']) {	// (Attr's own; the rest are Node's, answered otherwise)
	defineProperty(Attr.prototype, k, Object.getOwnPropertyDescriptor(AttrNode.prototype, k));
	delete AttrNode.prototype[k];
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
	if (ns === null && c > 0 && docof(i)._xml)	// (as an XML parser made it: the prefix's namespace where it stands)
		for (let e = i; e && N.kind(e) === ELEMENT; e = N.parent(e)) {
			const v = N.attr(e, 'xmlns:' + pre);
			if (v)
				return [v, pre, k.slice(c + 1)];
		}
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
	if (attrof(i, k) !== null && keyparts(i, k)[0] === ns)
		return k;
	if (foreignns(ns) && docof(i)._xml)	// (one the parser made)
		for (const a of attrkeys(i))
			if (a.endsWith(':' + local)) {
				const [n, , l] = keyparts(i, a);
				if (n === ns && l === local)
					return a;
			}
	return null;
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
	if (TTNEEDED) {	// (looked at before anything else is)
		const v = ttattr(i, a._local, a._ns, a.value);
		if (a._el === 0)
			a._v = v;
	}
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
	item(k) { if (k === undefined) opneeds('item', 'NamedNodeMap', 1, arguments.length); const l = attrkeys(MAPOF.get(this)); k >>>= 0; return k < l.length ? attrnode(MAPOF.get(this), l[k]) : null; }
	getNamedItem(name) {
		opneeds('getNamedItem', 'NamedNodeMap', 1, arguments.length);
		const i = MAPOF.get(this), k = qkey(i, attrname(i, name));
		return attrof(i, k) === null ? null : attrnode(i, k);
	}
	getNamedItemNS(ns, name) {
		opneeds('getNamedItemNS', 'NamedNodeMap', 2, arguments.length);
		const k = nskey(MAPOF.get(this), nsof(ns), str(name));
		return k === null ? null : attrnode(MAPOF.get(this), k);
	}
	setNamedItem(a) { return putattrnode(MAPOF.get(this), a); }
	setNamedItemNS(a) { return putattrnode(MAPOF.get(this), a); }
	removeNamedItem(name) { opneeds('removeNamedItem', 'NamedNodeMap', 1, arguments.length); return this._drop(this.getNamedItem(name)); }
	removeNamedItemNS(ns, name) { opneeds('removeNamedItemNS', 'NamedNodeMap', 2, arguments.length); return this._drop(this.getNamedItemNS(ns, name)); }
}
hidden(NamedNodeMap.prototype, {_drop(a) {
	if (!a)
		throw domerr('NotFoundError', 'No item with that name was found.');
	delattr(MAPOF.get(this), a._key);
	return a;
}});
// what is indexed and has a length is gone through by them, as an array is (Web IDL 3.7.9)
function iterated(...l) {
	for (const C of l)
		defineProperty(C.prototype, Symbol.iterator, {value: Array.prototype[Symbol.iterator], writable: true, configurable: true});
}
iterated(NamedNodeMap);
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
	const b = N.box(i), g = INWORKER ? 0 : drawnunder(i);
	if (g)
		return geobox(i, g, b);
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
	get customElementRegistry() { return cereg(idof(this)); }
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
	getAttribute(name) { if (name === undefined) opneeds('getAttribute', 'Element', 1, arguments.length); const i = idof(this); return attrof(i, qkey(i, attrname(i, name))); }
	getAttributeNS(ns, name) { if (name === undefined) opneeds('getAttributeNS', 'Element', 2, arguments.length); const i = idof(this), k = nskey(i, nsof(ns), str(name)); return k === null ? null : attrof(i, k); }
	setAttribute(name, v) {
		if (v === undefined) opneeds('setAttribute', 'Element', 2, arguments.length);
		const i = idof(this);
		name = attrname(i, name);
		if (!ATTRNAME.test(name))
			throw badname(name);
		v = TTNEEDED || isobj(v) ? ttattr(i, name, null, v) : str(v);
		const k = qkey(i, name);
		setattr(i, k.endsWith('\0') ? name : k, v);
	}
	setAttributeNS(ns, name, v) {
		if (v === undefined) opneeds('setAttributeNS', 'Element', 3, arguments.length);
		const i = idof(this), [n, pre, local] = qualified(ns, name, ATTRNAME);
		v = TTNEEDED || isobj(v) ? ttattr(i, local, n, v) : str(v);
		if (n === XMLNS && local === 'lang' && N.ns(i) === 0)
			N.setattr(i, '\u0000xmllang', v);	// (one written in HTML is not this: style's xmllang)
		const k = nsattr(n, local);
		if (attrof(i, k) === null)
			newprefix(i, k, n, pre);
		setattr(i, k, v);
	}
	removeAttribute(name) { if (name === undefined) opneeds('removeAttribute', 'Element', 1, arguments.length); const i = idof(this); delattr(i, qkey(i, attrname(i, name))); }
	removeAttributeNS(ns, name) {
		if (name === undefined) opneeds('removeAttributeNS', 'Element', 2, arguments.length);
		const i = idof(this), k = nskey(i, nsof(ns), str(name));
		if (ns === XMLNS && str(name) === 'lang')
			N.delattr(i, '\u0000xmllang');
		if (k !== null)
			delattr(i, k);
	}
	hasAttribute(name) { if (name === undefined) opneeds('hasAttribute', 'Element', 1, arguments.length); const i = idof(this); return attrof(i, qkey(i, attrname(i, name))) !== null; }
	hasAttributeNS(ns, name) { if (name === undefined) opneeds('hasAttributeNS', 'Element', 2, arguments.length); return nskey(idof(this), nsof(ns), str(name)) !== null; }
	hasAttributes() { return N.attrs(idof(this)).length > 0; }
	toggleAttribute(name, force = undefined) {
		if (name === undefined) opneeds('toggleAttribute', 'Element', 1, arguments.length);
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
	getAttributeNodeNS(ns, name) { if (name === undefined) opneeds('getAttributeNodeNS', 'Element', 2, arguments.length); return this.attributes.getNamedItemNS(ns, name); }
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
	getAttributeNode(name) { if (name === undefined) opneeds('getAttributeNode', 'Element', 1, arguments.length); return this.attributes.getNamedItem(name); }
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
	get innerHTML() { const i = idof(this); return !isxml(i) && N.ns(i) === 0 && VOIDS.has(N.name(i)) ? '' : isxml(i) ? N.children(templateholder(i), false).map((c) => xmltext(c)).join('') : N.markup(i, false, noscripting(i)); }
	set innerHTML(v) {
		const i = idof(this);
		const tf = ttparsed(v === null ? '' : v, 'Element innerHTML', this, i);
		if (tf) {
			wrap(templateholder(i)).replaceChildren(tf);
			return;
		}
		v = ttvet('HTML', v === null ? '' : v, 'Element innerHTML', this);
		// the fragment parsing algorithm in the element's context: raw
		// text and RCDATA elements hold the markup as text
		if (N.ns(i) === 0 && RAWTEXT.has(N.name(i))) {
			Reflect.apply(Object.getOwnPropertyDescriptor(Node.prototype, 'textContent').set, this, [v]);
			return;
		}
		if (N.ns(i) === 0 && (N.name(i) === 'textarea' || N.name(i) === 'title')) {
			this.textContent = rcdata(v);
			return;
		}
		replaceall(templateholder(i), fragparse(v, i));
	}
	get outerHTML() { const i = idof(this); return isxml(i) ? xmltext(i) : N.markup(i, true, noscripting(i)); }
	set outerHTML(v) {
		const i = idof(this), p = N.parent(i), tf = ttparsed(v === null ? '' : v, 'Element outerHTML', this, p || i);
		v = tf ? '' : ttvet('HTML', v === null ? '' : v, 'Element outerHTML', this);
		if (!p)
			return;
		if (N.kind(p) === DOCUMENT && !CONTENTS.has(p) && !(wrap(p) instanceof DocumentFragment))
			throw domerr('NoModificationAllowedError', "Failed to set the 'outerHTML' property on 'Element': This element's parent is of type '#document', which is not an element node.");
		const f = N.create(DOCUMENT, '', 0);
		if (!tf)
			for (const n of fragparse(v, p))
				N.insert(f, n, 0);
		insertnode(p, tf || wrap(f), N.next(i), i);
	}
	insertAdjacentHTML(where, html) {
		opneeds('insertAdjacentHTML', 'Element', 2, arguments.length);
		const f = N.create(DOCUMENT, '', 0), i = idof(this), at = lower(str(where));
		const out = at === 'beforebegin' || at === 'afterend', tf = ttparsed(html, 'Element insertAdjacentHTML', this, out && N.parent(i) || i);
		html = tf ? '' : ttvet('HTML', html, 'Element insertAdjacentHTML', this);
		if (out && !(N.parent(i) && N.kind(N.parent(i)) === ELEMENT))
			throw domerr('NoModificationAllowedError', 'The element has no parent.');
		if (!out && at !== 'afterbegin' && at !== 'beforeend')
			throw domerr('SyntaxError', "The value provided ('" + where + "') is not one of 'beforeBegin', 'afterBegin', 'beforeEnd', or 'afterEnd'.");
		const at0 = out ? N.parent(i) : i;	// (in the html element it is what is in a body)
		for (const n of fragparse(html, at0, N.name(at0) === 'html' && N.ns(at0) === 0 ? 'body' : undefined))
			N.insert(f, n, 0);
		adjacent(this, where, tf || wrap(f));
	}
	insertAdjacentElement(where, el) { if (el === undefined) opneeds('insertAdjacentElement', 'Element', 2, arguments.length); return adjacent(this, where, el); }
	insertAdjacentText(where, text) { if (text === undefined) opneeds('insertAdjacentText', 'Element', 2, arguments.length); adjacent(this, where, document.createTextNode(text)); }
	querySelector(sel) { if (sel === undefined) opneeds('querySelector', 'Element', 1, arguments.length); return wrap(select(idof(this), sel, false)); }
	querySelectorAll(sel) { if (sel === undefined) opneeds('querySelectorAll', 'Element', 1, arguments.length); return new NodeList(KEY, select(idof(this), sel, true).map(wrap)); }
	matches(sel) { if (sel === undefined) opneeds('matches', 'Element', 1, arguments.length); return matches(idof(this), sel); }
	pseudo(type) {
		idof(this);
		if (!arguments.length)
			throw new TypeError("Failed to execute 'pseudo' on 'Element': 1 argument required, but only 0 present.");
		return pseudoel(this, this, type);
	}
	webkitMatchesSelector(sel) { if (sel === undefined) opneeds('webkitMatchesSelector', 'Element', 1, arguments.length); return matches(idof(this), sel); }
	msMatchesSelector(sel) { return matches(idof(this), sel); }
	closest(sel) {
		if (sel === undefined) opneeds('closest', 'Element', 1, arguments.length);
		const i = idof(this);
		for (let p = i; p && N.kind(p) === ELEMENT; p = N.parent(p))
			if (matches(p, sel, i))
				return wrap(p);
		return null;
	}
	getElementsByTagName(name) { if (name === undefined) opneeds('getElementsByTagName', 'Element', 1, arguments.length); const i = idof(this); name = str(name); return live(this, 'tag ' + name, () => bytag(i, name)); }
	getElementsByTagNameNS(ns, name) { if (name === undefined) opneeds('getElementsByTagNameNS', 'Element', 2, arguments.length); return bytagns(idof(this), ns, name); }
	getElementsByClassName(names) { if (names === undefined) opneeds('getElementsByClassName', 'Element', 1, arguments.length); const i = idof(this); names = str(names); return live(this, 'class ' + names, () => N.descendants(i, N.quirks && !(otherdocs && docof(i) !== document) ? 'classq' : 'class', names), {gen: byattrs}); }
	remove() { removenode(idof(this)); }
	before(...nodes) { CHILDNODE.before.apply(this, nodes); }
	after(...nodes) { CHILDNODE.after.apply(this, nodes); }
	replaceWith(...nodes) { CHILDNODE.replaceWith.apply(this, nodes); }
	append(...nodes) { insertnode(idof(this), nodesof(nodes, idof(this)), 0); }
	prepend(...nodes) { insertnode(idof(this), nodesof(nodes, idof(this)), N.first(idof(this))); }
	moveBefore(node, child) {
		if (arguments.length < 2 || !isnode(node) || child !== null && child !== undefined && !isnode(child))
			throw new TypeError("Failed to execute 'moveBefore': parameters are not of type 'Node'.");
		movenode(idof(this), node, child === null || child === undefined ? 0 : refid(idof(this), child));
	}
	replaceChildren(...nodes) { replacekids(idof(this), nodes); }
	getBoundingClientRect() {
		const [shown, x, y, w, h] = seenbox(idof(this));
		const [, , sx, sy] = N.viewport(idof(this));
		return shown ? new DOMRect(x - sx, y - sy, w, h) : new DOMRect(0, 0, 0, 0);
	}
	getClientRects() {
		// a box each: an inline element's are its lines'; none in what is drawn only where it is asked for
		if (N.ns(idof(this)) === 1 && this.closest('clipPath, mask, marker, pattern, defs, symbol, linearGradient, radialGradient, filter') || shownnot(this))
			return new DOMRectList(KEY, []);
		const b = seenbox(idof(this)), r = (b[0] & 3) === 2 || drawnunder(idof(this)) ? b[0] ? b.slice(1, 5) : [] : N.rects(idof(this)), a = [];
		const [, , sx, sy] = N.viewport(idof(this));
		for (let k = 0; k + 3 < r.length; k += 4)
			a.push(new DOMRect(r[k] - sx, r[k + 1] - sy, r[k + 2], r[k + 3]));
		if (!a.length && this.isConnected && N.computed(idof(this), 'display') === 'inline' && !this.firstChild) {
			// an inline box with nothing in it has a box still, of no size where it would be
			const p = this.previousElementSibling || this.parentElement, q = p && p.getBoundingClientRect();
			a.push(q ? new DOMRect(p === this.parentElement ? q.left : q.right, q.top, 0, 0) : new DOMRect(0, 0, 0, 0));
		}
		return new DOMRectList(KEY, a);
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
			return scrolledview(framedoc(i))[3];
		const s = N.elscroll(i, 0, 0, false);
		return s ? s[1] : 0;
	}
	set scrollTop(v) {
		const i = idof(this);
		if (isviewportel(i)) {
			scrollgo(framedoc(i), N.viewport(i)[2], +v | 0);
			return;
		}
		const s = N.elscroll(i, 0, 0, false);
		if (s)
			scrollgo(i, s[0], scrollnum(v));
	}
	get scrollLeft() {
		const i = idof(this);
		if (isviewportel(i))
			return scrolledview(framedoc(i))[2];
		const s = N.elscroll(i, 0, 0, false);
		return s ? s[0] : 0;
	}
	set scrollLeft(v) {
		const i = idof(this);
		if (isviewportel(i)) {
			scrollgo(framedoc(i), scrollnum(v), N.viewport(i)[3]);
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
	getHTML(o) { return gethtml(this, o, 'Element'); }
	attachShadow(init) {
		if (arguments.length === 0 || init === null || typeof init !== 'object' && typeof init !== 'function' && init !== undefined)
			throw new TypeError("Failed to execute 'attachShadow' on 'Element': 1 argument required, but only " + arguments.length + ' present, or it is no ShadowRootInit.');
		const mode = init && init.mode, slots = init && init.slotAssignment !== undefined ? str(init.slotAssignment) : 'named';
		if (mode === undefined || !['open', 'closed'].includes(str(mode)))
			throw new TypeError("Failed to execute 'attachShadow' on 'Element': Failed to read the 'mode' property from 'ShadowRootInit': " + (mode === undefined ? 'Required member is undefined.' : "The provided value '" + str(mode) + "' is not a valid enum value of type ShadowRootMode."));
		if (!['named', 'manual'].includes(slots))
			throw new TypeError("Failed to execute 'attachShadow' on 'Element': Failed to read the 'slotAssignment' property from 'ShadowRootInit': The provided value '" + slots + "' is not a valid enum value of type SlotAssignmentMode.");
		const target = init.referenceTarget === undefined || init.referenceTarget === null ? null : str(init.referenceTarget);
		const nm = N.name(idof(this)), own = docofid(idof(this)), given = cegiven(init, 'attachShadow');
		const reg = given !== undefined ? given : ceof(own);	// (its document's)
		if (given && given._at && given._at !== own)
			throw domerr('NotSupportedError', "Failed to execute 'attachShadow' on 'Element': the page's registry is for the page's document.");
		if (N.ns(idof(this)) !== 0 || !(SHADOWHOSTS.has(nm) || cename(nm)))
			throw domerr('NotSupportedError', "Failed to execute 'attachShadow' on 'Element': This element does not support attachShadow");
		if ((CUSTOM.size || CESCOPED.size) && cedef(idof(this))?.noshadow)
			throw domerr('NotSupportedError', "Failed to execute 'attachShadow' on 'Element': attachShadow is disabled by disabledFeatures static field.");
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
		hidden(sr, {_host: this, _mode: str(mode), _delegates: !!init.delegatesFocus, _slots: slots, _clonable: !!init.clonable, _serial: !!init.serializable, _declared: false, _nullkept: false});
		hidden(this, {_shadowroot: sr});
		if (target !== null)
			sr.referenceTarget = target;
		if (sr._mode === 'open')
			hidden(this, {_shadow: sr});
		if (slots === 'manual')
			N.setattr(f, '\0manual', '');
		N.attachshadow(idof(this), f);
		SHADOWS.push(sr);
		if (!reg || reg._at !== own)
			ceset(f, reg);
		return sr;
	}
	get shadowRoot() { return this._shadow || null; }
	get assignedSlot() { return assignedslotof(idof(this)); }
	// (the page's view, not the screen: an element that fills the window it is in)
	requestFullscreen(options = {}) {
		if (!(this instanceof Element))
			return Promise.reject(nobrand());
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
	setPointerCapture(pointerId) {
		const f = fingerof(pointerid(this, 'setPointerCapture', pointerId, arguments.length));
		if (!this.isConnected)
			throw domerr('InvalidStateError', "Failed to execute 'setPointerCapture' on 'Element': InvalidStateError");
		if (f)
			f.wants = this;
		else if (downat || othersheld)
			CAPTURE = this;
	}
	releasePointerCapture(pointerId) {
		const f = fingerof(pointerid(this, 'releasePointerCapture', pointerId, arguments.length));
		if (f)
			f.wants === this && (f.wants = null);
		else if (CAPTURE === this)
			CAPTURE = null;
	}
	hasPointerCapture(pointerId) { const k = pointerid(this, 'hasPointerCapture', pointerId, arguments.length), f = fingerof(k); return f ? f.wants === this : k === 1 && CAPTURE === this; }
	// CSSOM View 6: with a box, and not hidden in the ways asked about
	checkVisibility(o = undefined) {
		const i = idof(this), want = (...k) => o !== undefined && o !== null && k.some((n) => !!o[n]);
		if (N.box(i)[0] === 0 || cvskips(i) & 1)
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
function scrolledview(d = 0) {	// (d: a frame's document)
	const v = N.viewport(d), r = d || v[2] || v[3] || laidgen !== N.gen() ? rootel(d) : 0;	// (or to where its snap positions now have it)
	if (!r)
		return v;
	N.elscroll(r, 0, 0, false);
	if (d === 0)
		laidgen = N.gen();
	return N.viewport(d);
}
function rootel(d = 0) {
	return firstel(N.first(d || 1));
}

function firstel(c) {
	while (c && N.kind(c) !== ELEMENT)
		c = N.next(c);
	return c;
}

// the root and the body measure the viewport, as in standards mode
// whether a fixed i is placed by an element, not by the view
function infixedcb(i) {
	for (let a = flatup(i); a && N.kind(a) === ELEMENT; a = flatup(a))
		if (N.computed(a, '\0fixcb') === '1')
			return true;
	return false;
}
// CSSOM View's offsetParent: the nearest positioned ancestor (a td,
// th or table for an element that is not positioned itself), else the
// body; none for the root, the body, a fixed element or one with no box
function offsetparent(i) {
	if (!N.box(i)[0] || i === rootel(framedoc(i)) || N.name(i) === 'body')
		return 0;
	const pos = N.computed(i, 'position');
	if (pos === 'fixed' && !infixedcb(i))
		return 0;
	const own = pos !== 'static', up = SHADOWS.length ? flatup : N.parent;
	for (let a = up(i); a && N.kind(a) === ELEMENT; a = up(a)) {
		if (N.name(a) === 'body')
			return a;
		if (SHADOWS.length && !seenfrom(i, a)) {	// (in a shadow tree i is not in: not to be known of)
			if (N.computed(a, 'position') === 'fixed' && !infixedcb(a))
				return 0;
			continue;
		}
		if (N.computed(a, '\0abscb') === '1')
			return a;
		if (!own && N.ns(a) === 0 && ['td', 'th', 'table'].includes(N.name(a)))
			return a;
	}
	const b = docof(i).body;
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
		return b[k] - N.viewport(i)[3];	// from the viewport's top, which it stays by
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

// is i's box a table's? A fieldset's or a button's never is
function istablebox(i) {
	return /table$/.test(N.computed(i, 'display')) && !['fieldset', 'button'].includes(N.name(i));
}

// clientWidth (k 3) and clientHeight (4): the padding box; the
// viewport's for the element that stands for it; none for an inline
function clientsize(i, k) {
	if (isviewportel(i))
		return N.viewport(i)[k - 3];
	const s = N.elscroll(i, 0, 0, false);
	if (!s)
		return 0;
	if (istablebox(i)) {	// (with its borders, as offsetWidth)
		const b = N.box(i);
		return b[0] ? b[k] : s[k - 1];
	}
	return Math.max(0, s[k - 1] - (k === 3 ? inputpad(i, 'left') + inputpad(i, 'right') : inputpad(i, 'top') + inputpad(i, 'bottom')));
}
// what of an <input>'s padding its text is clipped at, which is then none
// of its client box: along its line
function inputpad(i, side) {
	if (N.name(i) !== 'input' || N.ns(i) !== 0 || !istextfield(i))
		return 0;
	const across = side === 'left' || side === 'right';
	return across === (N.computed(i, 'writing-mode') === 'horizontal-tb') ? Math.round(parseFloat(N.computed(i, 'padding-' + side))) || 0 : 0;
}

// scrollWidth (3) and scrollHeight (4): that and what overflows it
function scrollsize(i, k) {
	const s = N.elscroll(isviewportel(i) ? rootel(framedoc(i)) : i, 0, 0, false);
	return s ? Math.max(0, s[k + 1] - (k === 3 ? inputpad(i, 'left') + inputpad(i, 'right') : inputpad(i, 'top') + inputpad(i, 'bottom'))) : 0;	// (an input's as its client box)
}

function clientedge(i, side) {
	return N.elscroll(i, 0, 0, false) && i !== rootel(framedoc(i)) ? (istablebox(i) ? 0 : Math.round(parseFloat(N.computed(i, 'border-' + side + '-width'))) || 0) + inputpad(i, side) : 0;
}

// the topmost element at a point of the viewport, as the tree root
// (the document, or a shadow root) sees it: what is in a shadow tree
// inside it is its host
function hitpoint(root, x, y) {
	const d = framedoc(root), [w, h, sx, sy] = scrolledview(d);
	x = +x;
	y = +y;
	if (!(x >= 0 && y >= 0 && x <= w && y <= h))
		return 0;
	const i = seenby(root, N.nodeat(Math.floor(x) + sx, Math.floor(y) + sy, d) || rootel(d));
	return GEOMS.size && i && N.name(i) === 'canvas' && geohits(i, x + sx, y + sy)[0] || i;
}

function frompoint(root, x, y) {
	const i = hitpoint(root, x, y);
	return i ? wrap(i) : null;
}

// where a caret would be put by a press at a point: the node, the offset
// in it. The text nearest it in what is under it, by line and then along
// the line; a control's is a place in its value
function caretunder(x, y, roots = []) {	// (roots: the shadow trees that may be looked in)
	let i = hitpoint(1, x, y);
	for (let sr; i && (sr = roots.find((r) => idof(r._host) === i)); ) {
		const n = hitpoint(idof(sr), x, y);
		if (!n || n === i || treeroot(n) !== idof(sr))
			break;
		i = n;
	}
	if (!i)
		return null;
	if (N.ns(i) === 1 || N.computed(i, 'content-visibility') === 'hidden')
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
	const d = framedoc(root), a = [], [w, h, sx, sy] = scrolledview(d);
	x = +x;
	y = +y;
	if (!(x >= 0 && y >= 0 && x <= w && y <= h))
		return a;
	const seen = new Set();
	let last = 0;	// (what has a pseudo-element under something else is there twice)
	const over = (i) => {	// an inline box round what was hit, which only its content draws
		for (const r of wrap(i).getClientRects())
			if (x >= r.left && x < r.right && y >= r.top && y < r.bottom)
				return true;
		return false;
	};
	for (const n of N.textrects('\0at ' + (Math.floor(x) + sx) + ' ' + (Math.floor(y) + sy), false, d)) {
		const i = seenby(root, n);
		if (!i || i === last || seen.has(i) && N.computed(i, 'display') === 'inline')
			continue;
		seen.add(last = i);
		if (GEOMS.size && N.name(i) === 'canvas')
			for (const e of geohits(i, x + sx, y + sy))
				a.push(wrap(e));
		a.push(wrap(i));
		for (let p = N.parent(i); p && N.kind(p) === ELEMENT && N.ns(p) !== 1 && N.computed(p, 'display') === 'inline'; p = N.parent(p))
			if (!seen.has(p) && N.computed(p, 'pointer-events') !== 'none' && N.computed(p, 'visibility') === 'visible' && over(p)) {
				seen.add(p);
				a.push(wrap(p));
			}
	}
	const top = rootel(d);
	if (top && !seen.has(top))
		a.push(wrap(top));
	return a;
}
// the element node i is, or is in, as a tree sees it: the host of a
// shadow tree it is in; 0 if it is not of that tree at all
function seenby(root, i) {
	while (i && N.kind(i) !== ELEMENT)
		i = W[i] instanceof ShadowRoot ? idof(W[i]._host) : N.parent(i);
	for (let r; i && (r = treeroot(i)) !== root; ) {
		const sr = W[r];
		if (!(sr instanceof ShadowRoot) || inclusiveshadow(sr, W[root]))	// (what a tree is in is seen from it)
			break;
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
function nodesof(list, at = 0) {	// (at: a node of the document they go into)
	if (list.length === 1 && isnode(list[0]))
		return list[0];
	const f = N.create(DOCUMENT, '', 0);
	if (at && otherdocs)
		ownedby(f, docof(at));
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
function simplesel(i, sel, all = true) {
	const m = SIMPLESEL.exec(sel);
	if (!m || !(m[1] || m[2] || m[3]) || m[1] && lower(m[1]) !== m[1])	// (an SVG element's name in mixed case: the engine's)
		return null;
	if (m[1] && m[1] !== '*' && otherdocs && docof(i)._xml || m[3] && N.quirks)	// (whose names have prefixes; classes without case)
		return null;
	const tag = m[1] && m[1] !== '*' ? lower(m[1]) : null, id = m[2], classes = m[3] ? m[3].slice(1).split('.') : null;
	let cands;
	if (id !== undefined) {
		if (all || tag || classes)
			cands = N.descendants(i, 'ids', id);
		else {
			const e = N.descendants(i, 'id', id);
			cands = e ? [e] : [];
		}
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

// the element that the address of i's document, a frame's, has for its
// fragment, for the host's :target (the page's own is the page's)
function marktarget(i) {
	const d = FRAMEDOCS.size ? treeroot(i) : 0;
	if (d < 2 || !FRAMEDOCS.has(d))
		return;
	const h = /#(.+)$/.exec(W[d].URL);
	let e = 0;
	if (h) {
		e = N.descendants(d, 'id', h[1]);
		if (!e)
			try { e = N.descendants(d, 'id', decodeURIComponent(h[1])); } catch (x) {}
	}
	if (N.attr(d, '\0target') !== String(e))
		N.setattr(d, '\0target', String(e));
}
let marking = false;	// validmarks is at it
function select(i, sel, all) {
	sel = selfor(i, sel);
	if (sel.includes(':target'))
		marktarget(i);
	if (sel.indexOf('\\') >= 0) {	// (escapes are the host's to read; at the end, one of nothing: Syntax 4.3.7)
		sel = sel.replace(/\r\n?|\f/g, '\n');
		return selectall(i, /(?:^|[^\\])(?:\\\\)*\\$/.test(sel) ? sel.slice(0, -1) + '\ufffd' : sel, all);
	}
	const fast = simplesel(i, sel, all);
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
	if (String(sel).includes(':target'))
		marktarget(i);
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

// the document templates' contents are of, which no window shows
let inertdoc = null;
const GIVEN = new Set();	// the contents a document has adopted: of it since
const contentof = (i) => CONTENTS.has(i = treeroot(i)) && !GIVEN.has(i);
const templatedoc = () => inertdoc || (inertdoc = newdoc(HTMLDocument, HTMLTYPE, 0));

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
		if (N.ns(t) === 0 && N.first(t) !== 0 && !TEMPLATES.has(t))
			splittemplates(templatecontent(t));
}

function templateholder(i) {
	return N.name(i) === 'template' && N.ns(i) === 0 ? templatecontent(i) : i;
}

// geometry.js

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

// a constructed sheet's text, its url()s against the address it was given
function based(sh, t) {
	if (sh._base === null || !/url\(/i.test(t))
		return t;
	let base;
	try { base = new URL(sh._base, document.baseURI).href; } catch (x) { return t; }
	return t.replace(/"(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*'|url\(\s*("(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*'|[^"'()\s]*)\s*\)/gi, (m, u) => {
		if (u === undefined || (u = unquote(u)) === '' || u[0] === '#')
			return m;
		const p = parseurl(u, base);
		return p ? 'url("' + serialize(p).replace(/"/g, '%22') + '")' : m;
	});
}
function pushadopted(root) {
	const l = ADOPTED.get(root) || [];
	const t = l.filter((sh) => !sh._disabled && !(sh._media && !G.matchMedia(sh._media).matches)).map((sh) => based(sh, sh._rules.map((r) => r._src()).join('\n')));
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
	const l = [], own = wrap(root), doc = isdoc(own) ? own : docof(root);
	for (const sh of v || []) {
		if (sh === undefined && quiet)
			continue;
		if (!(sh instanceof CSSStyleSheet))
			throw new TypeError("Failed to set the 'adoptedStyleSheets' property: Failed to convert value to 'CSSStyleSheet'.");
		if (!sh._constructed || sh._doc !== doc)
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

// a style element that counts for nothing, by the page's policies
const unstyled = (i) => CSPS.length > 0 && docof(i) === document && !cspstyled('style-src-elem', i, N.textof(i));
// a document's or shadow root's sheets
function sheetsof(root) {
	const l = [];
	for (const i of select(root, 'style, link[rel~=stylesheet i]', true)) {
		if (N.name(i) === 'style' && unstyled(i) || N.name(i) === 'style' && (!/^\s*(text\/css)?\s*$/i.test(N.attr(i, 'type') || '') || N.ns(i) > 1) || N.name(i) === 'link' && N.attr(i, 'disabled') !== null)
			continue;
		l.push(stylesheet(i));
	}
	return l;
}

// the sheet of i is none of its any more (HTML 4.6.7.14, 4.2.6)
function unsheet(i) {
	const sh = SHEETS.get(i);
	if (N.attr(i, '\0off') !== null)
		N.delattr(i, '\0off');
	if (N.attr(i, '\0css') !== null)
		N.delattr(i, '\0css');
	if (!sh)
		return;
	(sh._title = sh.title, sh._dirty = false, sh._owner = 0);
	SHEETS.delete(i);
	DIRTYSHEETS.delete(sh);
}
// the title whose sheets apply, of those that have one (CSSOM 6.2.1: the
// preferred CSS style sheet set): the first's that is no alternate
// (a style sheet's element with a title)
const sheetnames = (n) => N.kind(n) === ELEMENT && (N.name(n) === 'style' || N.name(n) === 'link') && !!N.attr(n, 'title');
function preferredset() {
	const was = N.attr(1, '\0preferred');
	if (was !== null)
		return was;
	for (const i of select(1, 'style[title], link[title][rel~=stylesheet i]:not([rel~=alternate i], [disabled])', true)) {
		const t = N.attr(i, 'title');
		if (t !== '')
			return t;
	}
	return null;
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
		else if (open.length && c === open[open.length - 1]) {
			open.pop();
			if (c === '}' && !open.length && /^\s*@/.test(s.slice(from, i)))	// (an at-rule ends with its block: it is none of these)
				from = i + 1;
		} else if (c === ';' && !open.length) {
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
// the logical property group a property is of, and whether it says so
// logically (Logical 1 4): null for one of none
const LOGICAL = [/^()((?:scroll-)?(?:padding|margin))-(?:top|right|bottom|left|(block|inline)-(?:start|end))$/, /^()()(?:top|right|bottom|left|inset-(block|inline)-(?:start|end))$/,
	/^(border)-(?:top|right|bottom|left|(block|inline)-(?:start|end))-(width|style|color)$/, /^(min-|max-|contain-intrinsic-)?()(?:width|height|(block|inline)-size)$/,
	/^(border)-()(?:(?:top|bottom)-(?:left|right)|(start|end)-(?:start|end))-radius$/, /^()(overflow|overscroll-behavior)-(?:x|y|(block|inline))$/];
function logicalof(n) {
	for (let k = 0; k < LOGICAL.length; k++) {
		const r = LOGICAL[k].exec(n);
		if (r)
			return k === 2 ? [k + r[3], r[2] !== undefined] : [k + (r[1] || '') + r[2], r[3] !== undefined];
	}
	return null;
}
// whether one of n's group that maps the other way is after it in m
function passed(m, n) {
	const g = m.size > 1 ? logicalof(n) : null;
	if (!g)
		return false;
	let after = false;
	for (const k of m.keys()) {
		if (k === n)
			after = true;
		else if (after) {
			const h = logicalof(k);
			if (h && h[0] === g[0] && h[1] !== g[1])
				return true;
		}
	}
	return false;
}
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
		} else if (o && passed(m, n))	// (CSSOM 6.6.1: after those of its group that map the other way)
			m.delete(n);
		else if (o && o[0] === v && o[1] === pri && (v !== '' || o[2] && sh && o[2].text === sh.text))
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
		let name = p.slice(0, k).trim();
		if (name.startsWith('--') && name.indexOf('\\') >= 0 && !/\s/.test(name.replace(/\\(?:[0-9a-f]{1,6}\s?|[^])/gi, '')))
			name = cssunescape(name).replace(/\s/g, '\ufffd');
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
	const done = new Set(), all = m.get('all');
	for (const [k, d] of m) {
		if (done.has(k) || all && all !== d && d[0] === all[0] && d[1] === all[1] && byall(k))	// (said by all)
			continue;
		let name = k.startsWith('--') && /[^-\w\u0080-\uffff]/.test(k) ? cssid(k) : k, v = d[0];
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
			const p = x === undefined || !o.extra ? cssprop(name) : null, d = p ? declared(p.name, o.quirks && o.quirks() ? quirky(p.name, v.trim()) : v.trim()) : x && {name, text: x, long: [name, x]};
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

// a value as a document in quirks mode takes it: a length with no unit
// is px, a colour needs no '#' (css.b's quirkdecls)
const QUIRKLENGTH = /^(background-position|border-spacing|border-((top|right|bottom|left)-)?width|top|right|bottom|left|font-size|((min|max)-)?(width|height)|letter-spacing|word-spacing|(margin|padding)(-(top|right|bottom|left))?|text-indent|vertical-align)$/;
const QUIRKCOLOUR = /^((background|border(-(top|right|bottom|left))?)-)?color$/;
function quirky(name, v) {
	const w = QUIRKLENGTH.test(name) ? (s) => /^[+-]?(\d+|\d*\.\d+)$/.test(s) && +s !== 0 ? s + 'px' : s :
		QUIRKCOLOUR.test(name) ? (s) => /^\+?\d[\da-f]{0,5}$/i.test(s) ? '#' + (+s.match(/\d+/)[0] + s.replace(/^\+?\d+/, '')).padStart(6, '0') : /^[a-f]([\da-f]{2}|[\da-f]{5})$/i.test(s) ? '#' + s : s : null;
	return w && /^[\w+.\s-]*$/.test(v) ? v.split(/\s+/).map(w).join(' ') : v;
}

function inlinestyle(i) {
	let s = STYLES.get(i);
	if (!s) {
		let of, m = new Map(), ours = false;	// (ours: the text is as unparsedecls writes it)
		s = styledecl({
			readonly: false,
			// (the attribute's text, read again only when it is another)
			quirks: () => { const d = framedoc(i); return d ? W[d]._quirks : N.quirks; },
			decls: () => {
				const t = N.attr(i, 'style');
				if (t !== of)
					(of = t, m = parsedecls(t), ours = false);
				return m;
			},
			save: (n, more) => {
				(of = more && of && ours ? of + ' ' + more : unparsedecls(n), m = n, ours = true);
				if (CSPS.length || FRAMEDOCS.size && framedoc(i))	// (what policies say of the attribute is not said of this: csp.b)
					N.setattr(i, '\0cssom', of);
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
		if (value('color') === '')	// (one with no style has none)
			return [];
		const s = COMPUTEDNAMES ? '' : value('');
		if (s !== '')
			COMPUTEDNAMES = {l: [...new Set([...s.split(' ').filter((x) => x), ...FLOWNAMES])].sort((a, b) => (a[0] === '-') - (b[0] === '-') || (a < b ? -1 : a > b ? 1 : 0))};
		return COMPUTEDNAMES ? COMPUTEDNAMES.l : [];
	};
	// its custom properties, after the rest
	let own = [], at = -1;
	const customs = () => {
		if (at !== N.gen()) {
			own = value('\0customs').split(' ').filter((x) => x);
			at = N.gen();
		}
		return own;
	};
	const m = {
		get: (name) => [value(name), ''],
		has: (name) => value(name) !== '',
		keys: () => [...names(), ...customs()][Symbol.iterator](),
		get size() { return names().length + customs().length; },
		at: (k) => { const l = names(); return k < l.length ? l[k] : customs()[k - l.length]; },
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
		// a custom element's constructor, through new or an upgrade (which
		// gives the class to the object there is: custom.js)
		const [o, n] = ceconstruct(new.target);
		if (n === 0)
			return o;
		super(KEY, n);
		W[n] = this;
		if (Object.getPrototypeOf(this) !== o)
			Object.setPrototypeOf(this, o);
	}
	get style() { return inlinestyle(idof(this)); }
	set style(v) { const s = this.style; if (Object(s) !== s) throw new TypeError("'style' is not an object."); Reflect.set(s, 'cssText', v, s); }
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
		if (N.name(i) === 'label' && N.ns(i) === 0 && this.control && (!canfocus(i) || !N.box(i)[0])) {	// (what it labels has it)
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
		if (old === i || !indocument(i) || !canfocus(i) && i !== anyfocus && !userscroller(i) || inertat(i) || canvasoff(i) || i !== anyfocus && !renders(i))
			return;
		if (old && TYPED.has(old))
			committed(old);
		if (activemark && activemark !== i && !pointerfocus) {	// (what the focus leaves is let go of)
			markactive(0);
			spacedown = 0;
		}
		if (!pointerfocus)
			(N.press(0), navnew = false);
		focused = i;
		if (istextfield(i))
			ctltext = i;
		// a control the pointer focused is :focus and not :focus-visible
		// unless it takes text, as Chrome has it, nor is what a script
		// then focuses until a key is pressed (style.b reads the mark)
		if (old && N.attr(old, NORING) !== null)
			N.delattr(old, NORING);
		const ring = o ? o.focusVisible : undefined;
		if (ring === undefined ? bypointer === (framedoc(i) || 1) && !textentry(i) : !ring)
			N.setattr(i, NORING, '');
		N.focus(i);
		fgfocused(i);
		interestat('focus', i);
		showctlsel();
		if (!pointerfocus && edithost(i) === i) {	// (its caret is there before anything hears of the focus)
			const s = selof(showndoc(i));
			if (!(s.focusNode && this.contains(s.focusNode)))
				s.collapse(...firstplace(i));
		}
		if (old && W[old])
			fire(W[old], 'blur', {composed: true, relatedTarget: this}, FocusEvent), fire(W[old], 'focusout', {bubbles: true, composed: true, relatedTarget: this}, FocusEvent);
		const from = old && showndoc(old) === showndoc(i) ? wrap(old) : null;
		fire(this, 'focus', {composed: true, relatedTarget: from}, FocusEvent);
		fire(this, 'focusin', {bubbles: true, composed: true, relatedTarget: from}, FocusEvent);
		cvnow();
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
			fire(this, 'blur', {composed: true}, FocusEvent);
			fire(this, 'focusout', {bubbles: true, composed: true}, FocusEvent);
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
	showPopover(o = undefined) { showpopover(idof(this), true, popsource(o)); }
	hidePopover() { hidepopover(idof(this), true, true, true, null); }
	togglePopover(o = undefined) {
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
	const u = docparse(v, undefined, i);
	return u ? serialize(u) : v;
}
// an address the page gives: its query is in the page's encoding (HTML 2.5.1)
function docparse(v, base = undefined, i = 0) {	// (i: whose; one of a document scripts made is in UTF-8)
	base = base ?? (i ? wrap(i).baseURI : baseurl());
	const u = parseurl(v, base);
	if (!u || i && docof(i) !== document && !docof(i)._frame || !/[^\0-\x7f]/.test(v) || !/^(https?|ftp|file):$/.test(u.protocol))
		return u;
	v = str(v).toWellFormed().replace(/[\t\n\r]/g, '');
	const q = v.indexOf('?'), h = v.indexOf('#');
	if (q < 0 || h >= 0 && h < q)
		return u;
	const said = v.slice(q, h < 0 ? undefined : h), fd = i ? framedoc(i) : 0, cs = fd && W[fd]._charset;
	// (a frame's page has an encoding of its own)
	const sent = fd ? said.replace(/[^\0-\x7f]/g, (c) => {
		const b = bytesout(c, cs || 'utf-8');
		return b.startsWith('&#') ? '%26%23' + b.slice(2, -1) + '%3B' : b.replace(/[^!-~]/g, (x) => '%' + x.charCodeAt(0).toString(16).toUpperCase().padStart(2, '0'));
	}) : N.encquery(said);
	return sent === said ? u : parseurl(v.slice(0, q) + sent + (h < 0 ? '' : v.slice(h)), base);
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
		case 'w':	// (a USVString)
			get = function () { return N.attr(idof(this), attr) || ''; };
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
// An element's nonce is kept beside its attribute (\0nonce, which csp.b
// reads too) once a script gives it one, or once it is hidden: in a page
// whose server sent a policy the attribute of an element put in the page
// is emptied, as style sheets can read it (HTML 3.2.6.4)
const nonceof = (i) => N.attr(i, '\0nonce') ?? N.attr(i, 'nonce') ?? '';
let hidenonces = false;	// (csp.js)
function hidenonce(i) {
	const v = N.attr(i, 'nonce');
	if (!v)
		return;
	const was = nonceof(i);
	setattr(i, 'nonce', '');
	N.setattr(i, '\0nonce', was);
}
// (focusgroup: keys.js)
reflect(HTMLElement, [['focusGroup', 'focusgroup', 't'], ['focusGroupStart', 'focusgroupstart', 'b']]);
defineProperty(HTMLElement.prototype, 'nonce', {
	get() { return nonceof(idof(this)); },
	set(v) { N.setattr(idof(this), '\0nonce', str(v)); }, enumerable: true, configurable: true});

// the parts of a URL, as HTMLAnchorElement and Location have them
function urlparts(C, getu, setu) {
	for (const p of ['protocol', 'username', 'password', 'host', 'hostname', 'port', 'pathname', 'search', 'hash']) {
		defineProperty(C.prototype, p, {
			get() {
				const u = getu(this);
				return u ? URLPARTS[p].get(u) : p === 'protocol' ? ':' : '';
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
	['rel'], ['relList', 'rel', 't'], ['download'], ['hreflang'], ['type'], REFERRER, ['ping', 'ping', 'w'],
	['coords'], ['charset'], ['name'], ['rev'], ['shape']]);
shownin(HTMLAnchorElement.prototype, {toString() { return hrefof(this, HTMLAnchorElement); }});
defineProperty(HTMLAnchorElement.prototype, 'text', {get() { return this.textContent; }, set(v) { this.textContent = v; }, configurable: true});
urlparts(HTMLAnchorElement, (a) => { const h = N.attr(idof(a), 'href'); return h === null ? null : docparse(h, undefined, idof(a)); },
	(a, v) => setattr(idof(a), 'href', v));
const HTMLAreaElement = htmlclass('HTMLAreaElement', ['area'], [['href', 'href', 'u'], ['alt'], ['coords'], ['shape'], ['target'], ['rel'],
	['relList', 'rel', 't'], ['download'], ['ping', 'ping', 'w'], REFERRER, ['hreflang'], ['type'], ['noHref', 'nohref', 'b']]);
urlparts(HTMLAreaElement, (a) => { const h = N.attr(idof(a), 'href'); return h === null ? null : docparse(h, undefined, idof(a)); },
	(a, v) => setattr(idof(a), 'href', v));
shownin(HTMLAreaElement.prototype, {toString() { return hrefof(this, HTMLAreaElement); }});
const HTMLScriptElement = htmlclass('HTMLScriptElement', ['script'], [['src', 'src', 'u'], ['type'],
	['charset'], ['defer', 'defer', 'b'], ['noModule', 'nomodule', 'b'], ['integrity'], CROSSORIGIN,
	REFERRER, ['event'], ['htmlFor', 'for'], PRIORITY]);
defineProperty(HTMLScriptElement.prototype, 'async', {
	get() { return N.attr(idof(this), 'async') !== null || !PARSERSCRIPT.has(idof(this)) && !ASYNCOFF.has(idof(this)); },
	set(v) { if (v) setattr(idof(this), 'async', ''); else { delattr(idof(this), 'async'); ASYNCOFF.add(idof(this)); } },
	configurable: true});
defineProperty(HTMLScriptElement.prototype, 'text', {get() { return scripttext(idof(this)); }, set(v) { this.textContent = str(v); }, configurable: true});
reflect(HTMLScriptElement, [['blocking', 'blocking', 't']]);
shownin(HTMLScriptElement, {supports(t) { opneeds('supports', 'HTMLScriptElement', 1, arguments.length); t = str(t); return t === 'classic' || t === 'module'; }});
const HTMLLinkElement = htmlclass('HTMLLinkElement', ['link'], [['href', 'href', 'u'], ['blocking', 'blocking', 't'], ['rel'], ['relList', 'rel', 't'], ['type'],
	['media'], ['as', 'as', 'e', {k: ['fetch', 'audio', 'document', 'embed', 'font', 'image', 'manifest', 'object', 'report', 'script',
		'sharedworker', 'style', 'track', 'video', 'worker', 'xslt']}],
	CROSSORIGIN, ['hreflang'], ['integrity'], ['sizes', 'sizes', 't'], ['disabled', 'disabled', 'b'],
	REFERRER, PRIORITY, ['imageSrcset', 'imagesrcset'], ['imageSizes', 'imagesizes'], ['charset'], ['rev'], ['target']]);
defineProperty(HTMLLinkElement.prototype, 'sheet', {get() {
	const i = idof(this);
	return indocument(i) && N.attr(i, 'disabled') === null && /(^|\s)stylesheet(\s|$)/i.test(N.attr(i, 'rel') || '') ? stylesheet(i) : null;
}, configurable: true});
const HTMLImageElement = htmlclass('HTMLImageElement', ['img'], [['src', 'src', 'u'], ['alt'], ['srcset', 'srcset', 'w'],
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
	if (!isobj(this) || !(this instanceof Element))
		return Promise.reject(typeerr('Illegal invocation'));
	const i = idof(this);
	const bad = () => domerr('EncodingError', 'The source image cannot be decoded.');
	if (!imgsource(i))
		return Promise.reject(bad());
	if (indocument(i))
		return new Promise((ok, no) => {
			const at = imgurl(i);
			let n = 0;
			const look = () => {
				const st = indocument(i) && imgurl(i) === at ? N.image(i)[0] : 2;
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
shownin(HTMLImageElement.prototype, DECODE);
// images not in the document: node -> {url, st: 0 coming, 1 come, 2
// failed, size, then: what waits for it}
const LOOSEIMG = new Map();
const HADIMG = new Map();	// the sizes of those had, by URL (HTML's list of available images)
const IMGFETCH = 'mode no-cors\nAccept: image/webp,image/svg+xml,image/*,*/*;q=0.8\n';	// (as the page's own are asked for: page.b)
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
		if (!indocument(i))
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
	startfetch('GET', url, IMGFETCH, null, (status, st, u, header, body, err) => {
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
		if (!indocument(i) && imgsource(i) && lowascii(N.attr(i, 'loading') || '') !== 'lazy' && (heard(i) || drawnon && readystate !== 'complete'))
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
	const len = (n) => { const a = new RegExp('\\s' + n + '\\s*=\\s*["\']\\s*([0-9.]+)(px)?\\s*["\']').exec(m[0]); return a ? +a[1] : null; };
	const vb = /\sviewBox\s*=\s*["']\s*\S+[\s,]+\S+?[\s,]+([0-9.]+)[\s,]+([0-9.]+)/.exec(m[0]);
	let w = len('width'), h = len('height');
	if (vb && +vb[1] > 0 && +vb[2] > 0) {
		if (w === null && h === null)
			[w, h] = [+vb[1], +vb[2]];
		else if (w === null)
			w = h * vb[1] / vb[2];
		else if (h === null)
			h = w * vb[2] / vb[1];
	}
	return [w ?? 300, h ?? 150];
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
	if (!indocument(i)) {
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
		if (indocument(i))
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
function inframeurl(i, u) { const r = parseurl(u, docof(i).baseURI); return r ? serialize(r) : null; }
const LINKRELS = /(^|\s)(stylesheet|preload|modulepreload|prefetch)(\s|$)/i;
const LINKTOLD = new Map();
const RENDERHELD = new Set();	// the sheets put in by a script that no frame is to come before (blocking=render)
function linkwait(i, fetchit) {
	const rel = N.attr(i, 'rel') || '';
	const href = /(^|\s)preload(\s|$)/i.test(rel) && N.attr(i, 'imagesrcset') !== null && /^image$/i.test(N.attr(i, 'as') || '') ?
		N.computed(i, '\0currentsrc') : N.attr(i, 'href');
	if (!href || href.trim() === '' || !LINKRELS.test(rel))
		return;
	if (/(^|\s)stylesheet(\s|$)/i.test(rel)) {
		if (N.attr(i, 'disabled') !== null || N.attr(i, 'import') === null && !/^\s*(text\/css\s*(;[^]*)?)?$/i.test(N.attr(i, 'type') || ''))
			return;	// (no sheet, and not sent for)
		// one written that styles nothing now waits until the page is read,
		// and is then as one in its markup: told of and not sent for
		if (fetchit && !framedoc(i) && (loading ? !W[i] : fetchit === 'read') && (/(^|\s)alternate(\s|$)/i.test(rel) || N.attr(i, 'media') && !G.matchMedia(N.attr(i, 'media')).matches)) {
			if (loading)
				return;
			fetchit = false;
		}
	}
	const url = framedoc(i) ? inframeurl(i, href.trim()) : resolve(href.trim());
	if (url === null)
		return;
	const key = rel + ' ' + url;
	if (LINKTOLD.get(i) === key)
		return;
	LINKTOLD.set(i, key);
	const sheet = /(^|\s)stylesheet(\s|$)/i.test(rel);
	if (sheet && fetchit && readystate === 'loading' && blocksrender(i))
		RENDERHELD.add(i);
	const tell = (type) => {
		if (sheet && type === 'load' && !framedoc(i) && !N.image(0, true)[0]) {	// (applied before it is told of)
			settimer(tell, 10, [type], false);
			return;
		}
		SHEETSDUE.delete(i);
		RENDERHELD.delete(i);
		if (LINKTOLD.get(i) === key && indocument(i))
			fire(wrap(i), type, {});
	};
	if (sheet && readystate !== 'complete' && (fetchit || heard(i)))
		SHEETSDUE.add(i);
	if (!fetchit && !heard(i, ['error'])) {
		queuetask(() => tell('load'));
		return;
	}
	if (sheet)
		sheetgot(url, 0, (ok) => tell(ok ? 'load' : 'error'), !framedoc(i));
	else
		startfetch('GET', url, 'mode no-cors\n', null, (status, st, u, header, body, err) =>
			tell(err !== undefined || status < 200 || status >= 300 ? 'error' : 'load'), 'link');
}
// done is told whether the style sheet at url came, and was one, with
// every sheet it imports (HTML 4.6.7.13: critical subresources)
// (here: it is the page's own, which has what comes and does not send for it too)
function sheetgot(url, depth, done, here = false) {
	here &&= !/[\n#]/.test(url);
	if (here)
		N.computed(1, '\0coming ' + url);
	startfetch('GET', url, 'mode no-cors\n', null, (status, st, u, header, body, err) => {
		if (here) {
			const type = err === undefined ? parseheaders(header || '').get('content-type') || '' : '', text = body || '', plain = !/[^\0-\x7f]/.test(text);
			const bad = err !== undefined ? String(err).replace(/\n/g, ' ') || 'not fetched' : status < 200 || status >= 300 ? 'the server answered ' + status : '';
			if (bad || plain || /charset\s*=\s*"?utf-8/i.test(type))
				N.computed(1, '\0had ' + [url, bad, type.replace(/\n/g, ' '), u || url, text].join('\n'));
			else
				N.computed(1, '\0had ' + url);	// (in what, only its bytes tell)
		}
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
		if (!here)
			N.computed(1, '\0had ' + url);	// (the page need not wait for it when it is next styled)
		importsgot(body || '', u || url, depth, done, here);
	});
}
function importsgot(text, base, depth, done, here = false) {
	const urls = [];
	let t = text.replace(/\/\*[^]*?\*\//g, '');
	for (let m; m = /^\s*(?:@charset[^;]*;|@layer[^;{]*;|@import\s*(?:url\(\s*(?:"([^"]*)"|'([^']*)'|([^)"']*?))(?:\s+[-a-z]+\([^()]*\))*\s*\)|"([^"]*)"|'([^']*)')([^;]*)(?:;|$))/i.exec(t); t = t.slice(m[0].length)) {
		const u = m[1] ?? m[2] ?? m[3] ?? m[4] ?? m[5];
		if (u !== undefined)
			try { urls.push(new URL(cssunescape(u), base).href); } catch (x) { return done(false); }
	}
	if (!urls.length || depth > 4)
		return done(true);
	let left = urls.length, ok = true;
	for (const u of urls)
		sheetgot(u, depth + 1, (got) => { ok = ok && got; if (!--left) done(ok); }, here);
}
// an SVG <use> of what another document has is told whether that came
// (SVG 2 5.5; no data: URL is one, 16.1.3); sent for to know where
// something listens
const USETOLD = new Map();	// what each has last been told of, or is to be
function usewait(i) {
	const u = (N.attr(i, 'href') ?? N.attr(i, 'xlink:href') ?? '').trim();
	if (u === '' || u[0] === '#') {
		USETOLD.delete(i);
		return;
	}
	queuetask(() => {
		const at = indocument(i) && u === (N.attr(i, 'href') ?? N.attr(i, 'xlink:href') ?? '').trim() && heard(i) ? framedoc(i) ? inframeurl(i, u) : resolve(u) : null;
		if (at === null || USETOLD.get(i) === at || at.split('#')[0] === docof(i).URL.split('#')[0])
			return;
		USETOLD.set(i, at);
		const tell = (type) => { if (USETOLD.get(i) === at && indocument(i)) fire(wrap(i), type, {}); };
		if (!/^(https?|blob|file):/.test(at))
			return tell('error');
		startfetch('GET', at.split('#')[0], 'mode same-origin\ncredentials same-origin\n', null, (status, st, url, header, body, err) =>
			tell(err !== undefined || status < 200 || status >= 300 || !/^(image\/svg\+xml|(text|application)\/xml)\b/i.test(parseheaders(header || '').get('content-type') || '') ? 'error' : 'load'), 'use');
	});
}
// A <style>'s: told once its text, or its being in the page, has
// changed, after its imports; asked for only where something listens
const STYLETOLD = new Map();
const SHEETSDUE = new Set();	// style sheets' elements whose load events are to come, which the window's waits for
function stylewait(i) {
	if (STYLETOLD.has(i))
		return;
	if (CSPS.length && docof(i) === document && !cspstyled('style-src-elem', i, N.textof(i)))
		return;
	STYLETOLD.set(i, true);
	if (readystate !== 'complete' && heard(i))
		SHEETSDUE.add(i);
	queuetask(() => {
		STYLETOLD.delete(i);
		if (!indocument(i) || !heard(i) || !/^\s*(text\/css)?\s*$/i.test(N.attr(i, 'type') || '')) {
			SHEETSDUE.delete(i);
			return;
		}
		const tell = (ok) => {
			if (!indocument(i)) {
				SHEETSDUE.delete(i);
				return;
			}
			if (ok && !framedoc(i) && /@import/i.test(N.textof(i)) && !N.image(0, true)[0])	// (applied before it is told of)
				settimer(tell, 10, [ok], false);
			else {
				SHEETSDUE.delete(i);
				fire(wrap(i), ok ? 'load' : 'error', {});
			}
		};
		importsgot(N.textof(i), docof(i).baseURI, 0, tell, !framedoc(i));
	});
}

// A frame's load event: a frame is a picture of its document, made when
// the page is next laid out, so a task after it is put in or given
// another address is when it has loaded, as far as a script can tell.
// (An <iframe> is a page of its own: frames.js.)
const FRAMES = ['iframe', 'frame', 'object', 'embed'];	// (what an object shows, too)
const FRAMEWAIT = new Set();
function framewait(i) {
	if (FRAMEWAIT.has(i))
		return;
	FRAMEWAIT.add(i);
	isobject(i) && FRAMELOAD.add(i);
	queuetask(() => {
		FRAMEWAIT.delete(i);
		if (isobject(i) && !(indocument(i) && N.computed(i, 'display') !== 'none'))
			return FRAMELOAD.delete(i);	// (an object not shown loads nothing, HTML 4.8.7)
		if (isobject(i))
			objectwait(i, 0);
		else if (indocument(i))
			fire(wrap(i), 'load', {});
	});
}
// an object's data is sent for when it is laid out: told of when it has come
function objectwait(i, asked) {
	if (!indocument(i))
		return FRAMELOAD.delete(i);
	const st = N.image(i)[0];
	const u = N.attr(i, N.name(i) === 'object' ? 'data' : 'src');
	if (st === 4)	// (in another that shows something: it is nothing)
		FRAMELOAD.delete(i);
	else if (st === 0)
		settimer(objectwait, asked < 40 ? asked < 8 ? 1 + asked : 100 : 1000, [i, asked + 1], false);
	else if (st === 3 && isframe(i)) {	// (a page of its own: told of as an <iframe>'s is)
		const r = framerec(i);
		if (framesaid(i) === null) {	// (about:blank)
			FRAMELOAD.delete(i);
			fire(wrap(i), 'load', {});
		} else if (r && !r.came && asked < 100)
			settimer(objectwait, asked < 10 ? 20 : 100, [i, asked + 1], false);
		else	// (it has come, or is not waited for)
			FRAMELOAD.delete(i);
	} else {
		FRAMELOAD.delete(i);
		fire(wrap(i), st === 2 && N.name(i) === 'object' && u !== null && !/^\s*about:blank/i.test(u) ? 'error' : 'load', {});
	}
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
		indocument(i) ? imgwait(i) : loosewait(i);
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
// what the images with a choice show, for whether the size of their window
// chooses another (HTML 4.8.4.3.11)
const IMGENV = new Map();
function imgsized(doc) {
	for (const [i, e] of IMGENV) {
		if (!indocument(i)) {
			IMGENV.delete(i);
			continue;
		}
		if (framedoc(i) !== doc || IMGWAIT.has(i))
			continue;
		const src = N.computed(i, '\0currentsrc');
		if (src !== e.src) {
			[e.src, e.late] = [src, true];
			imgwait(i);
		}
	}
}
function imgask() {
	imgtimer = 0;
	for (const i of [...IMGWAIT]) {
		if (!indocument(i)) {
			IMGWAIT.delete(i);
			continue;
		}
		const st = N.name(i) === 'img' && noimage(i) ? 2 : N.image(i)[0];
		if (st === 0)
			continue;
		IMGWAIT.delete(i);
		IMGTOLD.add(i);
		if (N.name(i) === 'img' && (N.attr(i, 'srcset') !== null || inpicture(N.parent(i)))) {
			const e = IMGENV.get(i), late = e && e.late;
			IMGENV.set(i, {src: N.computed(i, '\0currentsrc'), late: false});
			if (framedoc(i))
				framesized(FRAMEDOCS.get(framedoc(i)));
			if (late && st !== 1)	// (one the size of the window chose, and there is none: not told of)
				continue;
		}
		st !== 1 && cspheard();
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
		const e = f === '' ? 0 : reftarget(N.descendants(treeroot(i), 'id', f));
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
	return selectabout(form, sel).filter((c) => formowner(c) === form);
}

function formcontrol(C) {
	defineProperty(C.prototype, 'form', {
		get() { return formseen(idof(this)); }, configurable: true});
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
	const v = ctlsel.get(focused), sel = focused && SELECTIONS.size ? SELECTIONS.get(showndoc(focused)) : null;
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
		const s = sel && sel.focusNode;
		if (s && !sel.isCollapsed)
			n = 0;	// (no caret with something selected)
		else if (s && wrap(focused).contains(s))
			[n, o] = [idof(s), sel.focusOffset];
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
	shownin(C.prototype, {
		select() {
			if (C === HTMLInputElement && !texty(this) && !textentry(idof(this)))
				return;
			set(this, 0, this.value.length, 'none');
			this.focus({preventScroll: true});
		},
		createValueRange(s, e) {
			opneeds('createValueRange', C.name, 2, arguments.length);
			if (!texty(this))
				throw domerr('NotSupportedError', "Failed to execute 'createValueRange' on '" + C.name + "': the input element's type ('" + this.type + "') has no text to be a range of.");
			const v = this.value;
			s >>>= 0;
			e >>>= 0;
			if (s > v.length || e > v.length)
				throw domerr('IndexSizeError', "Failed to execute 'createValueRange' on '" + C.name + "': The offset " + Math.max(s, e) + " is larger than the value's length (" + v.length + ').');
			return new OpaqueRange(KEY, idof(this), s, Math.max(s, e), v);
		},
		setSelectionRange(s, e, d) { opneeds('setSelectionRange', C.name, 2, arguments.length); need(this); set(this, s >>> 0, e >>> 0, d); },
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
			VALUERANGES.size && valueedited(idof(this), v, s, e - s, t.length);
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
let pickerwatch = 0, pickerwas = null;
function pickerbased() {
	const i = pickerwatch;
	if (!element(i) || N.attr(i, '\u0000select-open') === null) {
		pickerwas = null;
		return;
	}
	const base = pickerlook(i);
	if (pickerwas !== null && pickerwas !== base)
		dropdown(wrap(i), false);
	pickerwas = base;
}
// which of a select and its list have the look they can be given
const pickerlook = (i) => (N.computed(i, 'appearance') === 'base-select' ? 1 : 0) + (N.computed(i, '::picker(select) appearance') === 'base-select' ? 2 : 0);
// a select's list dropped down (:open), one at a time
const dropdown = (el, on) => {
	const i = idof(el);
	if (!on) {
		N.delattr(i, '\u0000select-open');
		if (focused && focused !== i && N.name(focused) === 'option' && el.contains(wrap(focused)))
			el.focus();
		return;
	}
	for (const o of document.querySelectorAll('select:open'))
		if (o !== el)
			N.delattr(idof(o), '\u0000select-open');
	const was = pickerlook(i);
	if (N.attr(i, '\u0000select-open') === null)
		N.setattr(i, '\u0000select-open', String(++toplayers));
	pickerwatch = i;
	pickerwas = was;
	pickerbased();
	pickerfocus(i);
};

shownin(HTMLInputElement.prototype, {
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
		textin(i, v === null ? '' : str(v));
		if ((v = this.value) !== old)
			fieldset(i), ctlsel.set(i, [v.length, v.length, 'none']);
	}, configurable: true});
// what a textarea held before its value was set: what reset gives it back
// (its text is its value here, HTML 4.10.11)
const TEXTDEFAULTS = new Map();
// i holding the text v alone
function textin(i, v) {
	replaceall(i, v === '' ? [] : [N.create(TEXT, '#text', 0)]);
	const t = N.first(i);
	if (t)
		N.setdata(t, v);
}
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
	for (const o of optsin(s)) {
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
			for (const o of optsin(idof(sel)))
				unsetstate(o, 'selected');
		if (v) setstate(i, 'selected', ''); else unsetstate(i, 'selected');
		if (sel) {
			N.attr(idof(sel), '\u0000none') !== null && N.delattr(idof(sel), '\u0000none');
			mirrorselect(idof(sel));
		}
	}, configurable: true});
defineProperty(HTMLOptionElement.prototype, 'index', {get() {
	const sel = this.closest('select');
	return sel ? optsin(idof(sel)).indexOf(idof(this)) : 0;
}, configurable: true});
// its select's (HTML 4.10.10), a select it is an option of
defineProperty(HTMLOptionElement.prototype, 'form', {get() {
	let groups = 0;
	for (let p = N.parent(idof(this)); p; p = N.parent(p)) {
		const t = N.ns(p) === 0 ? N.name(p) : '';
		if (t === 'select')
			return formseen(p);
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
	remove(k) { if (!arguments.length) opneeds('remove', 'HTMLOptionsCollection', 1, 0); OPTIONSOF.get(this).remove(+k); }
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
	const i = idof(this), l = live(this, 'options', () => optsin(i), {C: HTMLOptionsCollection, put: (k, o) => {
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
	return live(this, 'selectedOptions', () => optsin(i).filter((o) => wrap(o).selected), {gen: byany});
}, enumerable: true, configurable: true});
defineProperty(HTMLSelectElement.prototype, 'selectedIndex', {
	get() {
		const os = optsin(idof(this));
		const k = os.findIndex((o) => N.attr(o, 'selected') !== null);
		return k >= 0 || this.multiple ? k : os.indexOf(shownoption(idof(this)));
	},
	set(v) {
		const os = optsin(idof(this));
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
	get() { const k = this.selectedIndex; return k < 0 ? '' : wrap(optsin(idof(this))[k]).value; },
	set(v) {
		const os = optsin(idof(this));
		this.selectedIndex = os.findIndex((o) => wrap(o).value === str(v));
	}, configurable: true});
defineProperty(HTMLSelectElement.prototype, 'length', {get() { return optsin(idof(this)).length; }, configurable: true});
defineProperty(HTMLSelectElement.prototype, 'type', {get() { return this.multiple ? 'select-multiple' : 'select-one'; }, configurable: true});
shownin(HTMLSelectElement.prototype, {
	showPicker() {
		if (isdisabled(idof(this)))
			throw domerr('InvalidStateError', "Failed to execute 'showPicker' on 'HTMLSelectElement': HTMLSelectElement::showPicker() cannot be used on immutable controls.");
		if (!isactive())
			throw domerr('NotAllowedError', "Failed to execute 'showPicker' on 'HTMLSelectElement': HTMLSelectElement::showPicker() requires a user gesture.");
		consumeactivation();
		if (!N.box(idof(this))[0] || cvskips(idof(this)) & 1)
			throw domerr('NotSupportedError', "Failed to execute 'showPicker' on 'HTMLSelectElement': the element is not being rendered.");
		dropdown(this, true);
	},
	item(k) { opneeds('item', 'HTMLSelectElement', 1, arguments.length); return wrap(optsin(idof(this))[k >>> 0] || 0); },
	namedItem(name) { opneeds('namedItem', 'HTMLSelectElement', 1, arguments.length); return this.options.namedItem(name); },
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
	namedItem(name) { return LIVEOF.get(this)?.named(str(name)) ?? null; }	// (a number too)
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
shownin(HTMLFormElement.prototype, {
	submit() { if (indocument(idof(this))) submitform(idof(this), 0); },
	requestSubmit(submitter) {
		if (submitter !== undefined && submitter !== null) {
			const b = idof(submitter);
			if (!(submitter instanceof HTMLElement) || !(N.name(b) === 'button' && buttontype(b) === 'submit' ||
			    N.name(b) === 'input' && /^(submit|image)$/.test(lowertype(b))))
				throw new TypeError("Failed to execute 'requestSubmit' on 'HTMLFormElement': The specified element is not a submit button.");
			if (formowner(b) !== idof(this))
				throw domerr('NotFoundError', 'The specified element is not owned by this form element.');
		}
		if (indocument(idof(this)) && asksend(idof(this), submitter ? idof(submitter) : 0))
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
					cecall(c, 'formResetCallback', []);
					continue;
				}
				unmark(c, 'value');
				unmark(c, 'checked');
				if (TEXTDEFAULTS.has(c)) {
					textin(c, TEXTDEFAULTS.get(c));
					TEXTDEFAULTS.delete(c);
					CHANGEDTEXT.delete(c);
				}
				if (N.name(c) === 'select') {
					for (const o of optsin(c))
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
	return p && N.ns(p) === 0 && N.name(p) === 'fieldset' ? formseen(p) : null;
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
htmlclass('HTMLStyleElement', ['style'], [['type'], ['blocking', 'blocking', 't'], ['media'], ]);
defineProperty(G.HTMLStyleElement.prototype, 'disabled', {get() { const s = this.sheet; return s !== null && s.disabled; }, set(v) { if (!(this instanceof HTMLStyleElement)) throw new TypeError('Illegal invocation'); const s = this.sheet; if (s) s.disabled = v; }, enumerable: true, configurable: true});
defineProperty(G.HTMLStyleElement.prototype, 'sheet', {get() { const i = idof(this); return indocument(i) && /^\s*(text\/css)?\s*$/i.test(N.attr(i, 'type') || '') && !unstyled(i) ? stylesheet(i) : null; }, enumerable: true, configurable: true});
const HTMLBaseElement = htmlclass('HTMLBaseElement', ['base'], [['href', 'href', 'u'], ['target']]);
{
	const d = Object.getOwnPropertyDescriptor(HTMLBaseElement.prototype, 'href');
	d.get = getter('href', function () {	// (by the document's own address, whatever base it has: HTML 4.2.3)
		const i = idof(this), v = N.attr(i, 'href') ?? '', o = this.ownerDocument;
		const u = docparse(v, o._over && /^about:/.test(o.URL) ? o._from : o.URL, i);
		return u ? serialize(u) : v;
	}).get;
	defineProperty(HTMLBaseElement.prototype, 'href', d);
}
htmlclass('HTMLTitleElement', ['title']);
defineProperty(G.HTMLTitleElement.prototype, 'text', {get() { return N.textof(idof(this)); }, set(v) { this.textContent = v; }, configurable: true});
const HTMLIFrameElement = htmlclass('HTMLIFrameElement', ['iframe'], [['src', 'src', 'u'], ['srcdoc'], ['name'],
	['allow'], ['allowFullscreen', 'allowfullscreen', 'b'], ['width'], ['height'], LOADING, REFERRER, ['sandbox', 'sandbox', 't'],
	['align'], ['scrolling'], ['frameBorder', 'frameborder'], ['longDesc', 'longdesc', 'u'],
	['marginHeight', 'marginheight', 'z'], ['marginWidth', 'marginwidth', 'z']]);
htmlclass('HTMLFrameElement', ['frame'], [['src', 'src', 'u'], ['name'], ['scrolling'], ['frameBorder', 'frameborder'],
	['longDesc', 'longdesc', 'u'], ['noResize', 'noresize', 'b'], ['marginHeight', 'marginheight', 'z'], ['marginWidth', 'marginwidth', 'z']]);
htmlclass('HTMLFrameSetElement', ['frameset'], [['cols'], ['rows']]);
handlerprops(G.HTMLFrameSetElement.prototype, WINDOWEVENTS.concat(WINDOWSTOO), true);
htmlclass('HTMLEmbedElement', ['embed'], [['src', 'src', 'u'], ['type'], ['width'], ['height'], ['align'], ['name']]);
htmlclass('HTMLObjectElement', ['object'], [['data', 'data', 'u'], ['type'], ['name'], ['width'], ['height'],
	['useMap', 'usemap'], ['align'], ['archive'], ['code'], ['declare', 'declare', 'b'], ['hspace', 'hspace', 'U'], ['standby'],
	['vspace', 'vspace', 'U'], ['codeBase', 'codebase', 'u'], ['codeType', 'codetype'], ['border', 'border', 'z']]);
const HTMLTemplateElement = htmlclass('HTMLTemplateElement', ['template'], [['htmlFor', 'for'], ['shadowRootMode', 'shadowrootmode', 'e', {k: ['open', 'closed']}],
	['shadowRootDelegatesFocus', 'shadowrootdelegatesfocus', 'b'], ['shadowRootClonable', 'shadowrootclonable', 'b'], ['shadowRootSerializable', 'shadowrootserializable', 'b'],
	['shadowRootCustomElementRegistry', 'shadowrootcustomelementregistry'], ['shadowRootSlotAssignment', 'shadowrootslotassignment', 'e', {k: ['named', 'manual'], m: 'named', i: 'named'}]]);
defineProperty(HTMLTemplateElement.prototype, 'shadowRootReferenceTarget', {
	get() { return attrof(idof(this), 'shadowrootreferencetarget'); },
	set(v) { v === null || v === undefined ? delattr(idof(this), 'shadowrootreferencetarget') : setattr(idof(this), 'shadowrootreferencetarget', str(v)); }, enumerable: true, configurable: true});
defineProperty(HTMLTemplateElement.prototype, 'content', {get() { return wrap(templatecontent(idof(this))); }, configurable: true});
const HTMLCanvasElement = htmlclass('HTMLCanvasElement', ['canvas'], [['width', 'width', 'U', 300], ['height', 'height', 'U', 150]]);
handlerprops(HTMLCanvasElement.prototype, ['paint', 'elementgeometryupdate']);
function svgesc(s) { return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;'); }
for (const [C, prop, attr] of [[HTMLInputElement, 'defaultValue', 'value'], [HTMLInputElement, 'defaultChecked', 'checked'], [HTMLOptionElement, 'defaultSelected', 'selected']]) {
	const {set} = Object.getOwnPropertyDescriptor(C.prototype, prop);
	defineProperty(C.prototype, prop, {
		get: getter(prop, attr === 'value' ? function () { strictly(this, C); return attrof(idof(this), attr) || ''; } : function () { strictly(this, C); return attrof(idof(this), attr) !== null; }).get,
		set, enumerable: true, configurable: true});
}
// canvas.js
// media.js
htmlclass('HTMLSourceElement', ['source'], [['src', 'src', 'u'], ['type'], ['srcset', 'srcset', 'w'], ['sizes'], ['media'], ['width', 'width', 'U'], ['height', 'height', 'U']]);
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
defineProperty(G.HTMLMapElement.prototype, 'areas', {get: getter('areas', function () { strictly(this, G.HTMLMapElement); return live(this, 'areas', () => N.descendants(idof(this), 'name', 'area')); }).get, enumerable: true, configurable: true});
htmlclass('HTMLModElement', ['ins', 'del'], [['cite', 'cite', 'u'], ['dateTime', 'datetime']]);
htmlclass('HTMLTimeElement', ['time'], [['dateTime', 'datetime']]);
htmlclass('HTMLDataElement', ['data'], [['value']]);
htmlclass('HTMLDataListElement', ['datalist']);
defineProperty(G.HTMLDataListElement.prototype, 'options', {get: getter('options', function () { strictly(this, G.HTMLDataListElement); return live(this, 'options', () => N.descendants(idof(this), 'name', 'option')); }).get, enumerable: true, configurable: true});
htmlclass('HTMLSelectedContentElement', ['selectedcontent']);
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
shownin(G.HTMLSlotElement.prototype, {
	assignedNodes(opts = undefined) { return slotted(idof(this), !!(opts && opts.flatten)).map(wrap); },
	assignedElements(opts = undefined) { return slotted(idof(this), !!(opts && opts.flatten)).filter((i) => N.kind(i) === ELEMENT).map(wrap); },
	assign(...nodes) {
		strictly(this, G.HTMLSlotElement);
		for (const n of nodes)
			if (!(n instanceof Element) && !(n instanceof Text))
				throw new TypeError("Failed to execute 'assign' on 'HTMLSlotElement': Failed to convert value to '(Element or Text)'.");
		assignslot(idof(this), nodes.map(idof));
	},
});
for (const k of ['assignedNodes', 'assignedElements', 'assign'])
	defineProperty(G.HTMLSlotElement.prototype, k, {enumerable: true});
htmlclass('HTMLMenuElement', ['menu'], [['compact', 'compact', 'b']]);
htmlclass('HTMLDirectoryElement', ['dir'], [['compact', 'compact', 'b']]);
htmlclass('HTMLMarqueeElement', ['marquee'], [['behavior', 'behavior', 'e', {k: ['scroll', 'slide', 'alternate'], m: 'scroll'}],
	['bgColor', 'bgcolor'], ['direction', 'direction', 'e', {k: ['up', 'right', 'down', 'left'], m: 'left'}], ['height'],
	['hspace', 'hspace', 'U'], ['scrollAmount', 'scrollamount', 'U', 6], ['scrollDelay', 'scrolldelay', 'U', 85],
	['trueSpeed', 'truespeed', 'b'], ['vspace', 'vspace', 'U'], ['width']]);
shownin(G.HTMLMarqueeElement.prototype, {start() {}, stop() {}});
defineProperty(G.HTMLMarqueeElement.prototype, 'loop', {get: getter('loop', function () {	// (-1: for ever)
	strictly(this, G.HTMLMarqueeElement);
	const v = /^[ \t\n\f\r]*([-+]?\d+)/.exec(attrof(idof(this), 'loop') ?? '');
	return v && +v[1] > 0 ? +v[1] : -1;
}).get, set: setter('loop', function (v) {
	strictly(this, G.HTMLMarqueeElement);
	v |= 0;
	if (v <= 0 && v !== -1)
		throw domerr('IndexSizeError', `The provided value (${v}) is neither positive nor -1.`);
	setattr(idof(this), 'loop', String(v));
}), enumerable: true, configurable: true});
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
	insertData(o, s) { if (arguments.length < 2) opneeds('insertData', 'CharacterData', 2, arguments.length); replacedata(idof(this), o >>> 0, 0, str(s)); }
	deleteData(o, n) { if (arguments.length < 2) opneeds('deleteData', 'CharacterData', 2, arguments.length); replacedata(idof(this), o >>> 0, n >>> 0, ''); }
	replaceData(o, n, s) { if (arguments.length < 3) opneeds('replaceData', 'CharacterData', 3, arguments.length); replacedata(idof(this), o >>> 0, n >>> 0, str(s)); }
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
		if (arguments.length < 1) opneeds('splitText', 'Text', 1, arguments.length);
		const d = this.data, i = idof(this);
		o >>>= 0;
		if (o > d.length)
			throw domerr('IndexSizeError', 'The offset ' + o + ' is larger than the node\'s length (' + d.length + ').');
		const t = (this.ownerDocument || document).createTextNode(d.slice(o));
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
	constructor(key, i) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super(KEY, i);
	}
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
	getAttribute(k) { if (k === undefined) opneeds('getAttribute', 'ProcessingInstruction', 1, arguments.length); const v = this._attrs().get(str(k)); return v === undefined ? null : v; }
	hasAttribute(k) { if (k === undefined) opneeds('hasAttribute', 'ProcessingInstruction', 1, arguments.length); return this._attrs().has(str(k)); }
	setAttribute(k, v) {
		if (v === undefined) opneeds('setAttribute', 'ProcessingInstruction', 2, arguments.length);
		k = str(k);
		if (!/^[^\s"'<>\/=]+$/.test(k))
			throw domerr('InvalidCharacterError', "'" + k + "' is not a valid attribute name.");
		const m = this._attrs();
		m.set(k, str(v));
		this._save(m);
	}
	removeAttribute(k) { if (k === undefined) opneeds('removeAttribute', 'ProcessingInstruction', 1, arguments.length); const m = this._attrs(); if (m.delete(str(k))) this._save(m); }
	toggleAttribute(k, force = undefined) {
		if (k === undefined) opneeds('toggleAttribute', 'ProcessingInstruction', 1, arguments.length);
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
	getElementById(id) { if (id === undefined) opneeds('getElementById', 'DocumentFragment', 1, arguments.length); return wrap(N.descendants(idof(this), 'id', str(id))); }
	querySelector(sel) { if (sel === undefined) opneeds('querySelector', 'DocumentFragment', 1, arguments.length); return wrap(select(idof(this), sel, false)); }
	querySelectorAll(sel) { if (sel === undefined) opneeds('querySelectorAll', 'DocumentFragment', 1, arguments.length); return new NodeList(KEY, select(idof(this), sel, true).map(wrap)); }
	append(...nodes) { insertnode(idof(this), nodesof(nodes, idof(this)), 0); }
	prepend(...nodes) { insertnode(idof(this), nodesof(nodes, idof(this)), N.first(idof(this))); }
	moveBefore(node, child) {
		if (arguments.length < 2 || !isnode(node) || child !== null && child !== undefined && !isnode(child))
			throw new TypeError("Failed to execute 'moveBefore': parameters are not of type 'Node'.");
		movenode(idof(this), node, child === null || child === undefined ? 0 : refid(idof(this), child));
	}
	replaceChildren(...nodes) { replacekids(idof(this), nodes); }
}

class ShadowRoot extends DocumentFragment {
	constructor(key, i) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super(KEY, i);
	}
	get innerHTML() { return N.markup(idof(this), false, noscripting(idof(this))); }
	set innerHTML(v) {
		const f = ttparsed(v === null ? '' : v, 'ShadowRoot innerHTML', this, idof(this));
		if (f)
			this.replaceChildren(f);
		else
			replaceall(idof(this), fragparse(ttvet('HTML', v === null ? '' : v, 'ShadowRoot innerHTML', this), idof(this)));
	}
	get customElementRegistry() { return cereg(idof(this)); }
	getHTML(o) { return gethtml(this, o, 'ShadowRoot'); }
	get referenceTarget() { return N.attr(idof(this), '\0reftarget'); }
	set referenceTarget(v) {
		if (v === null || v === undefined)
			N.delattr(idof(this), '\0reftarget');
		else {
			REFTARGETS = true;
			N.setattr(idof(this), '\0reftarget', str(v));
		}
	}
	get host() { return this._host; }
	get mode() { return this._mode; }
	set fullscreenElement(v) { idof(this); }	// ([LegacyLenientSetter])
	get fullscreenElement() { idof(this); const f = fullscreenel(); return f && treeroot(idof(f)) === idof(this) ? f : null; }
	get delegatesFocus() { return !!this._delegates; }
	get slotAssignment() { return this._slots || 'named'; }
	get clonable() { return !!this._clonable; }
	get serializable() { return !!this._serial; }
	elementFromPoint(x, y) { return frompoint(idof(this), x, y); }
	elementsFromPoint(x, y) { twonumbers('elementsFromPoint', arguments); return allfrompoint(idof(this), x, y); }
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

// what naming the element e names: its shadow root may say an element in
// it by id (the WICG's reference target); 0 for nothing
let REFTARGETS = false;	// some root has said one
function reftarget(e) {
	for (let k = 0; REFTARGETS && e && k < 100 && N.name(e) !== 'form'; k++) {	// (a form is no host, and what is asked of one is looked for among its controls: back to here)
		const r = W[e] && W[e]._shadowroot, id = r ? N.attr(idof(r), '\0reftarget') : null;
		if (id === null)
			break;
		e = id === '' ? 0 : N.descendants(idof(r), 'id', id) || 0;
	}
	return e;
}
// the elements sel finds in i's tree, and in the trees its hosts are in
function selectabout(i, sel) {
	let root = treeroot(i), l = select(root, sel, true);
	if (!REFTARGETS)
		return l;
	while (W[root] instanceof ShadowRoot) {
		const h = idof(W[root]._host), out = select(treeroot(h), sel, true);
		const w = wrap(h), cut = out.findIndex((e) => w.compareDocumentPosition(wrap(e)) & 4);	// (a host's shadow tree is before what is in it)
		l = cut < 0 ? [...out, ...l] : [...out.slice(0, cut), ...l, ...out.slice(cut)];
		root = treeroot(h);
	}
	return l;
}
function formseen(i) {	// i's form as a script beside i sees it
	const f = formowner(i);
	return f && REFTARGETS ? retarget(wrap(f), wrap(i)) : wrap(f);
}

// markup with the shadow trees asked for (HTML 8.5.4)
function gethtml(top, o, C) {
	if (o !== undefined && !isobj(o) && o !== null)
		throw new TypeError(`Failed to execute 'getHTML' on '${C}': The provided value is not of type 'GetHTMLOptions'.`);
	const all = !!(o && o.serializableShadowRoots), given = new Set(o && o.shadowRoots !== undefined ? o.shadowRoots : []), t = idof(top);
	for (const r of given)
		if (!(r instanceof ShadowRoot))
			throw new TypeError(`Failed to execute 'getHTML' on '${C}': Failed to convert value to 'ShadowRoot'.`);
	const said = (r) => given.has(r) || all && !!r._serial, on = new Set();	// what has some of them below it
	const look = (i) => {
		for (const e of [i, ...N.descendants(i, 'name', '*')]) {
			const r = W[e] && W[e]._shadowroot;
			if (!r || !said(r))
				continue;
			for (let p = e; p && !on.has(p); p = N.parent(p) || (W[p] instanceof ShadowRoot ? idof(W[p]._host) : 0))
				on.add(p);
			look(idof(r));
		}
	};
	if (SHADOWS.length && (all || given.size))
		look(t);
	const inner = (i) => {
		if (!on.has(i))
			return N.markup(i, false, scriptless(i));
		let s = '';
		const r = W[i] && W[i]._shadowroot;
		if (r && said(r)) {
			s = `<template shadowrootmode="${r._mode}"`;
			for (const [has, a] of [[r._delegates, 'delegatesfocus'], [r._serial, 'serializable'], [r._slots === 'manual', 'slotassignment'], [r._clonable, 'clonable']])
				if (has)
					s += ` shadowroot${a}="${a === 'slotassignment' ? 'manual' : ''}"`;
			if (r.referenceTarget !== null)
				s += ` shadowrootreferencetarget="${r.referenceTarget.replace(/&/g, '&amp;').replace(/\xa0/g, '&nbsp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;')}"`;
			const reg = cereg(idof(r));
			if (reg !== ceof(docofid(i)) || reg && !reg._at)
				s += ' shadowrootcustomelementregistry=""';
			s += '>' + inner(idof(r)) + '</template>';
		}
		for (let c = N.first(i); c; c = N.next(c))
			if (on.has(c)) {	// (its tags, from the whole's)
				const whole = N.markup(c, true, scriptless(c)), end = N.markup(c, false, scriptless(c)).length + `</${N.name(c)}>`.length;
				s += whole.slice(0, whole.length - end) + inner(c) + `</${N.name(c)}>`;
			} else
				s += N.markup(c, true, scriptless(c));
		return s;
	};
	return inner(t);
}

// the shadow trees markup declares (<template shadowrootmode>), where a
// script asks for them
function declareshadows(top) {
	for (const t of select(top, 'template[shadowrootmode]', true)) {
		if (SANPLAIN.has(t))
			continue;
		const h = N.parent(t), mode = lowascii(N.attr(t, 'shadowrootmode')), has = (a) => N.attr(t, 'shadowroot' + a) !== null;
		if (!h || N.kind(h) !== ELEMENT || mode !== 'open' && mode !== 'closed') {
			if (N.first(t) !== 0)
				templatecontent(t);
			continue;
		}
		let r;
		try {
			r = wrap(h).attachShadow({mode, delegatesFocus: has('delegatesfocus'), clonable: has('clonable'), serializable: has('serializable'), referenceTarget: N.attr(t, 'shadowrootreferencetarget'),
				slotAssignment: lowascii(N.attr(t, 'shadowrootslotassignment') || '') === 'manual' ? 'manual' : 'named', ...(has('customelementregistry') ? {customElementRegistry: null} : {})});
		} catch (x) {
			continue;
		}
		const c = wrap(t).content;
		r.append(...c.childNodes);
		if (has('customelementregistry'))
			cenone([idof(r), ...N.descendants(idof(r), 'name', '*')]);
		r._declared = true;
		r._nullkept = has('customelementregistry');
		wrap(t).remove();
		declareshadows(idof(r));
	}
}
// what is of no registry till one is given it: a declared shadow tree that
// says so, and an element with a customelementregistry attribute and what
// is in it
function cenone(l) {
	for (const i of l)
		CEREG.set(i, null);
}
function cenones(top) {
	if (N.kind(top) === TEXT)
		return;
	for (const e of select(top, '[customelementregistry]', true))
		cenone([e, ...N.descendants(e, 'name', '*')]);
}
// ---- custom elements ----

const SHADOWHOSTS = new Set(['article', 'aside', 'blockquote', 'body', 'div', 'footer', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'header', 'main', 'nav', 'p', 'section', 'span']);
const SHADOWS = [];		// every shadow root, in the order they were made

// frames.js
// framerun.js

// custom.js

// an image whose source is a blob: URL: what the blob holds, for layout,
// as the browser cannot ask a page's scripts for it (imgsrc)
function blobimage(i, v) {
	const b = typeof v === 'string' && v.trim().startsWith('blob:') ? BLOBURLS.get(v.trim()) : null;
	if (b)
		N.setattr(i, '\u0000blob', 'data:' + (b.type || '') + ';base64,' + btoa(bytestr(b._b)));
	else if (N.attr(i, '\u0000blob') !== null)
		N.delattr(i, '\u0000blob');
}

// an object that shows an SVG is as large as its root says, from now on
// what a script has made that (page.b's svgsays reads it)
function svgrootsays(i) {
	const r = FRAMEDOCS.get(N.parent(i));
	if (!r || !isobject(r.el))
		return;
	let s = '<svg xmlns="http://www.w3.org/2000/svg"';
	for (const a of ['width', 'height', 'viewBox', 'preserveAspectRatio'])
		if (N.attr(i, a) !== null)
			s += ' ' + a + '="' + N.attr(i, a).replace(/[&"<]/g, ' ') + '"';
	N.setattr(r.el, '\0svg', s + '/>');
}
function attrchanged(i, name, old, v, of) {
	if (name === 'nonce')
		N.delattr(i, '\0nonce');	// (the attribute says it now)
	if (FRAMEDOCS.size && N.ns(i) === 1 && N.name(i) === 'svg' && /^(width|height|viewBox|preserveAspectRatio)$/.test(name))
		svgrootsays(i);
	if ((name === 'data' || name === 'src') && isobject(i)) {
		N.delattr(i, '\0svg');
		N.delattr(i, '\0framed');
		frameout(i);	// (what it showed is gone)
	}
	if (NAMED.size && NAMING.has(name))
		unnamed(i, name);
	if ((name === 'selected' || name === 'disabled' || name === 'multiple' || name === 'size') && N.ns(i) === 0 && ['select', 'option', 'optgroup'].includes(N.name(i)))
		pickerset(i), optionattr(i, name, v);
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
	if (focused && name === 'inert' && v !== null)
		requestAnimationFrame(() => { if (focused && inertat(focused)) wrap(focused).blur(); });
	if (N.name(i) === 'script' && (name === 'src' && N.ns(i) === 0 || name.endsWith('href') && N.ns(i) === 1) && N.attr(i, name) !== null && !STARTED.has(i) && connected(i))
		scriptinserted(i);
	if (N.ns(i) === 0 && (name === 'src' && ['img', 'embed'].includes(N.name(i)) || name === 'data' && N.name(i) === 'object'))
		blobimage(i, v);
	if ((name === 'src' || name === 'srcset') && (!loading || framedoc(i)) && (N.name(i) === 'img' || N.name(i) === 'input' && lowtype(i) === 'image') && N.ns(i) === 0 && indocument(i))
		imgwait(i);
	else if ((name === 'src' || name === 'srcset') && N.name(i) === 'img' && N.ns(i) === 0) {
		IMGTOLD.delete(i);
		loosewait(i);
	}
	imgchanged(i, name, old, v);
	if ((name === 'src' || name === 'srcdoc') && isframe(i) && connected(i) && (!loading || FRAMERECS.has(i) && (FRAMERECS.get(i).came || framehere(i) || isjsurl(framesaid(i) || ''))))
		framegoes(i, old === v);
	if ((name === 'data' && N.name(i) === 'object' || name === 'src' && N.name(i) === 'embed') && v !== null && !loading && N.ns(i) === 0 && indocument(i))
		framewait(i);
	if (name === 'disabled' && v !== null && old === null && N.name(i) === 'link' && N.ns(i) === 0) {
		unsheet(i);
		LINKTOLD.delete(i);
	}
	if ((name === 'href' || name === 'rel' || name === 'disabled' && v === null) && (!loading || i > parsedto) && N.name(i) === 'link' && N.ns(i) === 0 && indocument(i))
		linkwait(i, true);
	if ((name === 'href' || name === 'xlink:href') && !loading && N.name(i) === 'image' && N.ns(i) === 1)
		indocument(i) ? imgwait(i) : loosewait(i);
	if ((name === 'href' || name === 'xlink:href') && N.name(i) === 'use' && N.ns(i) === 1)
		usewait(i);
	if (name === 'src' && N.name(i) === 'track' && N.ns(i) === 0)
		tracksrc(wrap(i).track);
	else if (name === 'src' && (N.name(i) === 'video' || N.name(i) === 'audio' || N.name(i) === 'source' && v !== null && old === null) && N.ns(i) === 0) {
		if (N.name(i) !== 'source' && MEDIA.has(W[i]))
			mediaof(W[i]).reset();
		mediachanged(i);
	}
	if (name === 'controls' && MEDIA.has(W[i]))
		mediaof(W[i]).show();
	let w = W[i];
	if (!w)
		return;
	if (name.startsWith('on') && N.ns(i) === 0 && (N.name(i) === 'body' || N.name(i) === 'frameset') && docof(i) === document && w !== document.body && (WINDOWEVENTS.includes(name.slice(2)) || WINDOWSTOO.includes(name.slice(2)))) {
		// (any body's is the window's: HTML 8.1.8.2)
		const t = name.slice(2), was = handlerof(G, t) !== null;
		if (!HANDLERS.has(G))
			HANDLERS.set(G, new Map());
		HANDLERS.get(G).set(t, v === null ? null : inlinehandler(null, name, v, true));
		handlerset(G, t, was, v !== null);
	} else if (name.startsWith('on')) {
		if (w === document.body && (WINDOWEVENTS.includes(name.slice(2)) || WINDOWSTOO.includes(name.slice(2))))
			w = G;
		const t = name.slice(2), hm = HANDLERS.get(w), had = hm && hm.has(t) ? hm.get(t) !== null : old !== null && old !== undefined;
		if (hm)
			hm.delete(t);
		handlerset(w, t, had, v !== null);
	}
	w = W[i];
	if ((name === 'width' || name === 'height') && w instanceof HTMLCanvasElement)
		csized(w);
	if (CEDEFS.size) {
		ceattr(i, of ? of[2] : name, old, v, of ? of[0] : null);
		if (name === 'disabled' || name === 'form' || name === 'id')
			ceform(i), ceforms();
	}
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
		if (KNOWNTAGS.has(name) || cename(name))
			return HTMLElement;
		return HTMLUnknownElement;
	}
	case TEXT: return N.name(i) === '#cdata-section' ? CDATASection : Text;
	case COMMENT: return N.name(i).charCodeAt(0) === 63 ? ProcessingInstruction : Comment;
	case DOCTYPE: return DocumentType;
	default: return i === 1 ? HTMLDocument : DocumentFragment;
	}
}

function wrap(i, plain = false) {	// (plain: not made a custom one for it)
	if (!i)
		return null;
	let w = W[i];
	if (w)
		return w;
	const C = classof(i);
	w = new C(KEY, i);
	W[i] = w;
	if (C === HTMLSelectElement)
		selectnumbers(N.descendants(i, 'name', 'option').length);
	if (!plain && (CUSTOM.size || CESCOPED.size) && w instanceof HTMLElement) {
		const def = cedef(i);
		if (def && connected(i) && !inert(i))
			ceupgrade(i, def);
	}
	return w;
}

// url.js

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
	isSameOrigin(o) { this.#o; return this === o || this.#o !== null && this.#o === o.#o; }
	isSameSite(o) { this.#o; return this === o || this.#o !== null && o.#o !== null && siteof(this.#o) === siteof(o.#o); }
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
const BASESAID = new Map();	// what base-uri has said of each address (told of once)
function basesaid(u) {
	if (!BASESAID.has(u))
		BASESAID.set(u, cspblocks(['base-uri'], u));
	return BASESAID.get(u);
}
let basegen = -1, basefor = null, baseval = null;
function baseurl() {
	const f = running();	// (a frame's script asks: by its own document's)
	if (f && f.doc)
		return f.doc.baseURI;
	return pagebase();
}
function pagebase() {	// the page's own, whoever asks
	const g = N.gen();
	if (g === basegen && basefor === pageurl)
		return baseval;
	let r = pageurl;
	const b = N.descendants(1, 'name', 'base').find((e) => N.attr(e, 'href') !== null);
	if (b !== undefined) {
		const u = docparse(N.attr(b, 'href').trim(), pageurl);
		if (u && !(CSPS.length && basesaid(serialize(u))))
			r = serialize(u);
	}
	basegen = g;
	basefor = pageurl;
	baseval = r;
	return r;
}

function resolve(ref) {
	const u = docparse(str(ref));
	return u ? serialize(u) : null;
}

let NOORIGINS = null;
class Location {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	get href() { return pageurl; }
	set href(v) { navigate(v, notloaded()); }
	assign(v) { opneeds('assign', 'Location', 1, arguments.length); navigate(v, notloaded()); }
	replace(v) { opneeds('replace', 'Location', 1, arguments.length); navigate(v, true); }
	reload() { N.history('go', '', '', 0); }
	toString() { if (this !== location) throw new TypeError('Illegal invocation'); return pageurl; }
	get ancestorOrigins() { return NOORIGINS ||= new DOMStringList(KEY, []); }
}
urlparts(Location, () => parseurl(pageurl), (l, v) => navigate(v, notloaded()));
// a Location's protocol: what is no scheme is refused, and one not the
// web's is nowhere to go (HTML 7.2.4)
function locationprotocol(P, of, go) { defineProperty(P, 'protocol', {
	get() { const u = parseurl(of(this)); return u ? u.protocol : ':'; },
	set(v) {
		const u = parseurl(of(this));
		v = str(v);
		if (!/^[a-z][a-z0-9+.\-]*:/i.test((v + ':').replace(/[\t\n\r]/g, '')))
			throw domerr('SyntaxError', "Failed to set the 'protocol' property on 'Location': '" + v + "' is an invalid protocol.");
		if (!u)
			return;
		URLPARTS.protocol.set(u, v);
		if (/^https?:$/.test(u.protocol))
			go(this, serialize(u));
	}, enumerable: true, configurable: true}); }
locationprotocol(Location.prototype, () => pageurl, (l, v) => navigate(v, notloaded()));
// Location's hash is not a URL's (HTML, the Location hash setter): an
// empty value is an empty fragment, not none, and so moves the view
// within the page (to its top); a fragment the URL has already is
// nothing to do.  As a URL's, location.hash = "" dropped the fragment,
// which is a navigation to another document: the page loaded again, and
// a page that set it as it loaded loaded for ever.
function locationhash(P, of, go) { defineProperty(P, 'hash', {
	get() {
		const u = parseurl(of(this));
		return u ? URLPARTS.hash.get(u) : '';
	},
	set(v) {
		const u = parseurl(of(this));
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
		go(this, serialize(u));
	},
	enumerable: true, configurable: true,
}); }
locationhash(Location.prototype, () => pageurl, (l, v) => navigate(v, notloaded()));
Object.setPrototypeOf(FrameLocation.prototype, Location.prototype);	// (a frame's is one)
// a page not loaded yet that goes elsewhere is no entry of its own (HTML 7.4.2.2)
const notloaded = () => readystate !== 'complete' && !activated;

const sandboxhas = (s, w) => lowascii(s).split(/[\t\n\f\r ]+/).includes(w);
function navigate(v, replace) {
	const u = resolve(v);
	if (u === null)
		throw domerr('SyntaxError', "'" + v + "' is not a valid URL.");
	if (/^javascript:/i.test(u)) {
		queuetask(() => runjsurl(u));	// (HTML 7.4.2.3.2: navigated to, after this task)
		return;
	}
	const from = running(), boxed = from ? N.attr(from.el, 'sandbox') : null;
	if (boxed !== null && !sandboxhas(boxed, 'allow-top-navigation')) {
		console.error("not gone to: the frame's sandbox does not let it move the page: " + u);
		return;
	}
	const a = parseurl(u), b = parseurl(pageurl);
	if (a && b && serialize(a, true) === serialize(b, true) && a.fragment !== null) {
		// only the fragment: the view moves, the page stays
		if (toomany(PAGERATE))
			return;
		const old = pageurl;
		replace = replace || nodirective(u) === old;
		pageurl = nodirective(u);
		(historystate = null, histleft = '');
		if (!replace)
			(jointcut(), histlen = ++histat + 1);
		revealfor(a.fragment);
		N.navigate(u, replace, 'GET', '', '', true);
		fragfocus(a.fragment);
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
	const l = [], to = id ? wrap(1).getElementById(id) || wrap(1).getElementById(decoded(id)) : null;
	if (to)
		(navpoint(idof(to), 0), navnew = true);	// (Tab goes on from there)
	for (let p = to; p; p = p.parentElement)
		if (/^until-found$/i.test(p.getAttribute('hidden') || ''))
			l.push(p);
	for (const p of l) {
		fire(p, 'beforematch', {bubbles: true});
		p.removeAttribute('hidden');
	}
}
// what a fragment names is given the focus, if it takes it; otherwise
// nothing keeps it (HTML 7.4.6.4)
function fragfocus(id) {
	const to = id ? wrap(1).getElementById(id) || wrap(1).getElementById(decoded(id)) : null;
	if (!to)
		return;
	to.focus({preventScroll: true});
	if (focused && focused !== idof(to) && !wrap(focused).contains(to) && !(W[idof(to)]._shadowroot && flatin(focused, idof(to)))) {
		wrap(focused).blur();
		if (!focused && to.parentNode)
			navpoint(idof(to.parentNode), N.children(idof(to.parentNode), false).indexOf(idof(to)));	// (Tab goes on from there)
	}
}
function decoded(s) { return unpct(s); }

// a link that goes to a script, however it is spaced; one that is no URL goes nowhere
function scripturl(href) { return /^[\0- ]*j[\t\n\r]*a[\t\n\r]*v[\t\n\r]*a[\t\n\r]*s[\t\n\r]*c[\t\n\r]*r[\t\n\r]*i[\t\n\r]*p[\t\n\r]*t[\t\n\r]*:/i.test(href) && resolve(href) !== null; }
function runjsurl(u) {
	if (cspinline('script-src-elem', 0, u, true))
		return;
	let src = unpct(u.slice(u.indexOf(':') + 1));
	if (TTNEEDED)
		try {
			src = ttpassed('Script', src, 'Location href', null);
		} catch (x) {
			return;
		}
	const [bad, v] = N.eval(src, pageurl);
	if (bad)
		report(v);
}

class History {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	get length() { return jointlen(); }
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
		queuetask(() => {
			const k = n && jointgo(n);
			if (k || !n)
				N.history('go', '', '', k);
		});
	}
}

// a frame's, for its window (frames.js has its steps)
class FrameHistory extends History {
	#r;
	constructor(r) { super(KEY); this.#r = r; }
	#on() {
		if (this.#r.gone || !this.#r.doc)
			throw domerr('SecurityError', 'May not use a History object associated with a Document that is not fully active');
		return this.#r;
	}
	get length() { this.#on(); return jointlen(); }
	get state() { return frameat(this.#on()).state; }
	get scrollRestoration() { return frameat(this.#on()).rest; }
	set scrollRestoration(v) { if (v === 'auto' || v === 'manual') frameat(this.#on()).rest = v; }
	#entry(over, state, url) {
		const r = this.#on(), kept = pack(state, [], 0), b = parseurl(r.doc.URL);
		let u = r.doc.URL;
		if (url !== undefined && url !== null && str(url) !== '') {
			const a = parseurl(str(url), r.doc.baseURI);
			if (!rewrites(a, b))
				throw domerr('SecurityError', "A history state object with URL '" + (a ? serialize(a) : str(url)) + "' cannot be created in a document with origin '" + (b ? origin(b) : 'null') + "' and URL '" + r.doc.URL + "'.");
			u = serialize(a);
		}
		if (toomany(r))
			return;
		const to = {url: u, state: state === undefined ? null : unpack(kept, 0)[0], doc: r.doc, rest: frameat(r).rest};
		over || !r.came ? r.at = Object.assign(frameat(r), to) : framestep(r, to);
		hidden(r.doc, {_url: u});
	}
	pushState(state, title, url) { arity('pushState', arguments, 2); this.#entry(false, state, url); }
	replaceState(state, title, url) { arity('replaceState', arguments, 2); this.#entry(true, state, url); }
	back() { this.go(-1); }
	forward() { this.go(1); }
	go(n = 0) {
		const r = this.#on();
		n = n | 0;
		if (n === 0)
			framewin(r).location.reload();
		else
			history.go(n);
	}
}

// an entry for this document with a state of its script's (HTML 7.4.4,
// "shared history push/replace state steps").  More than 200 in ten
// seconds is a script run away with: no more are made for a while.
const PAGERATE = {};
function toomany(o) {	// o: the page's, or a frame's record
	const now = Date.now();
	if (!(now - o.since <= 10000))
		(o.made = 0, o.since = now);
	if (++o.made === 201)
		N.log('history: too many entries at once; the rest are not made');
	return o.made > 200;
}
// whether a document at b may say it is at a (HTML 7.4.4, "can have its
// URL rewritten"): the same but for its path and query, and those too
// where they are not the web's (a file's query may be another)
function rewrites(a, b) {
	if (!a || !b || a.protocol !== b.protocol || a.username !== b.username || a.password !== b.password || (a.host ?? '') !== (b.host ?? '') || (a.port ?? '') !== (b.port ?? ''))
		return false;
	const whole = (u) => { const s = serialize(u, true); return u.protocol === 'file:' ? s.replace(/\?.*/, '') : s; };
	return /^https?:$/.test(a.protocol) || whole(a) === whole(b);
}
function histentry(op, state, url) {
	const kept = pack(state, [], 0);	// (what is no state throws first)
	let u = pageurl;
	if (url !== undefined && url !== null) {
			u = str(url) === '' ? pageurl : resolve(url);
			if (u === null)
				throw domerr('SecurityError', 'bad URL');
			const a = parseurl(u), b = parseurl(pageurl);
			if (!rewrites(a, b))
				throw domerr('SecurityError', "A history state object with URL '" + u + "' cannot be created in a document with origin '" + origin(b) + "'.");
	}
	if (toomany(PAGERATE))
		return;
	pageurl = nodirective(u);
	(historystate = state === undefined ? null : unpack(kept, 0)[0], histleft = '');
	if (op === 'push')
		(jointcut(), histlen = ++histat + 1);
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
	get: {'get location'() { if (!isdoc(this)) nolist(); return idof(this) === 1 ? location : this._frame ? framewin(this._frame).location : null; }}['get location'],
	set: {'set location'(v) { if (!isdoc(this)) nolist(); if (idof(this) === 1) navigate(v, notloaded()); else if (this._frame) framewin(this._frame).location = v; }}['set location']};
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
		if (N.xml && i === 1)
			prefixed(1);
	}
	get rootElement() { const e = this.documentElement; return e instanceof SVGSVGElement ? e : null; }
	get documentElement() { return wrap(firstel(N.first(idof(this)))); }
	get head() { const r = firstel(N.first(idof(this))); return r ? wrap(N.children(r, true).find((c) => N.name(c) === 'head' && N.ns(c) === 0) || 0) : null; }
	get body() {
		const r = firstel(N.first(idof(this)));
		return r && N.name(r) === 'html' && N.ns(r) === 0 ?
			wrap(N.children(r, true).find((c) => (N.name(c) === 'body' || N.name(c) === 'frameset') && N.ns(c) === 0) || 0) : null;
	}
	set body(v) {
		v ??= null;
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
	get referrer() { return this._referrer || ''; }	// (a frame's alone: what a server is sent has none)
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
	get readyState() { return idof(this) === 1 ? readystate : this._state || 'complete'; }
	get characterSet() { return csname(idof(this) === 1 ? N.charset() : this._charset); }
	get charset() { return this.characterSet; }
	get inputEncoding() { return this.characterSet; }
	get contentType() { return this._type; }
	get compatMode() { return this._quirks ? 'BackCompat' : 'CSS1Compat'; }
	get hidden() { return false; }
	get visibilityState() { return idof(this) === 1 || this._frame ? 'visible' : 'hidden'; }
	get webkitVisibilityState() { return 'visible'; }
	get prerendering() { return false; }
	get wasDiscarded() { return false; }
	get designMode() { return this._design ? 'on' : 'off'; }
	set designMode(v) {	// (HTML 6.8.3)
		v = lowascii(str(v));
		if (idof(this) !== 1 && !this._frame || v !== 'on' && v !== 'off')
			return;
		this._design = v === 'on';
		if (this._design)
			DESIGNMODE = true;
		const s = selof(idof(this));
		if (this._design && !s.rangeCount && this.body)
			s.collapse(this.body, 0);
	}
	get dir() { const r = this.documentElement; return r && r.dir || ''; }
	set dir(v) { const r = this.documentElement; if (r) r.dir = v; }	// (dir-style-02b)
	get activeElement() {
		const d = idof(this);
		for (let i = focused; i; ) {	// (what a frame has the focus in is the frame, to who holds it)
			const at = showndoc(i);
			if (at === d)
				return retarget(wrap(i), this);
			i = at > 1 ? FRAMEDOCS.get(at).el : 0;
		}
		return this.body;
	}
	get defaultView() { return idof(this) === 1 ? G : this._frame ? framewin(this._frame) : null; }
	get currentScript() { return idof(this) === 1 ? currentScript : this._script || null; }
	get customElementRegistry() { return cereg(idof(this)); }
	get doctype() { return wrap(N.children(idof(this), false).find((c) => N.kind(c) === DOCTYPE) || 0); }
	get all() { return allof(this); }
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
	get styleSheets() {
		return this._sheets || (hidden(this, {_sheets: new StyleSheetList(KEY, () => sheetsof(idof(this)))}), this._sheets);
	}
	get adoptedStyleSheets() { return adoptedget(idof(this)); }
	set adoptedStyleSheets(v) { adoptedset(idof(this), v); }
	get fonts() { return FONTS; }
	get implementation() { return this._impl ||= new DOMImplementation(KEY, this); }
	get scrollingElement() { return idof(this) !== 1 ? this._frame ? this._quirks ? quirkscroller(this) : this.documentElement : null : N.quirks ? quirkscroller(this) : wrap(rootel()); }
	get fullscreenElement() { return fullscreenel(); }
	set fullscreenElement(v) {}	// ([LegacyLenientSetter])
	get webkitFullscreenElement() { return fullscreenel(); }
	get fullscreenEnabled() {
		const i = idof(this), r = i !== 1 && FRAMEDOCS.get(i);
		return i === 1 || !!r && !r.gone && !/(^|;)\s*fullscreen\s+'none'/i.test(N.attr(r.el, 'allow') || '');
	}
	set fullscreenEnabled(v) {}
	get fullscreen() { return !!fullscreenel(); }
	set fullscreen(v) {}
	get webkitFullscreenEnabled() { return true; }
	get pictureInPictureEnabled() { return false; }
	get featurePolicy() { return {allowsFeature() { return false; }, features() { return []; }, allowedFeatures() { return []; }}; }
	get permissionsPolicy() { return this.featurePolicy; }
	get lastModified() {
		const d = new Date(), two = (n) => String(n).padStart(2, '0');
		return `${two(d.getMonth() + 1)}/${two(d.getDate())}/${d.getFullYear()} ${two(d.getHours())}:${two(d.getMinutes())}:${two(d.getSeconds())}`;
	}
	getElementById(id) {
		if (arguments.length < 1) opneeds('getElementById', 'Document', 1, arguments.length);
		const i = N.descendants(idof(this), 'id', str(id));
		return i && idof(this) === 1 && yettocome(i) ? null : wrap(i);
	}
	getElementsByName(name) { if (arguments.length < 1) opneeds('getElementsByName', 'Document', 1, arguments.length); const i = idof(this); name = str(name); return live(this, 'name ' + name, () => N.descendants(i, 'nameattr', name).filter((e) => N.ns(e) === 0), {C: NodeList, gen: byattrs}); }
	getElementsByTagName(name) { if (arguments.length < 1) opneeds('getElementsByTagName', 'Document', 1, arguments.length); const i = idof(this); name = str(name); return live(this, 'tag ' + name, () => bytag(i, name)); }
	getElementsByTagNameNS(ns, name) { if (arguments.length < 2) opneeds('getElementsByTagNameNS', 'Document', 2, arguments.length); return bytagns(idof(this), ns, name); }
	getElementsByClassName(names) { if (arguments.length < 1) opneeds('getElementsByClassName', 'Document', 1, arguments.length); const i = idof(this); names = str(names); return live(this, 'class ' + names, () => N.descendants(i, N.quirks && !(otherdocs && docof(i) !== document) ? 'classq' : 'class', names), {gen: byattrs}); }
	querySelector(sel) { if (arguments.length < 1) opneeds('querySelector', 'Document', 1, arguments.length); return wrap(select(idof(this), sel, false)); }
	querySelectorAll(sel) { if (arguments.length < 1) opneeds('querySelectorAll', 'Document', 1, arguments.length); return new NodeList(KEY, select(idof(this), sel, true).map(wrap)); }
	createElement(name, options) {
		if (arguments.length < 1) opneeds('createElement', 'Document', 1, arguments.length);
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
		if (arguments.length < 2) opneeds('createElementNS', 'Document', 2, arguments.length);
		const [u, prefix, local] = qualified(ns, qname, ELEMENTNAME);
		const n = NSURIS.indexOf(u);
		if (n === 0 && prefix === null && lower(local) === local)
			return htmlelement(this, local, options);
		const reg = typeof options === 'object' ? cegiven(options, 'createElementNS') : undefined;
		if (reg && reg._at && reg._at !== idof(this))
			throw domerr('NotSupportedError', "Failed to execute 'createElementNS' on 'Document': a page's registry is for its own document.");
		const i = n >= 0 ? N.create(ELEMENT, local, n) : othernode(u, local);
		if (prefix !== null)
			PREFIXES.set(i, prefix);
		ownedby(i, this);
		if (reg !== undefined)
			ceset(i, reg);
		return wrap(i);
	}
	createTextNode(s) { if (arguments.length < 1) opneeds('createTextNode', 'Document', 1, arguments.length); return wrap(ownedby(textnode(str(s)), this)); }
	createComment(s) { if (arguments.length < 1) opneeds('createComment', 'Document', 1, arguments.length); const c = new Comment(str(s)); ownedby(idof(c), this); return c; }
	createCDATASection(s) {
		if (arguments.length < 1) opneeds('createCDATASection', 'Document', 1, arguments.length);
		if (!this._xml)
			throw domerr('NotSupportedError', 'This document is HTML, which has no CDATA sections.');
		if ((s = str(s)).includes(']]>'))
			throw domerr('InvalidCharacterError', "The data provided holds ']]>'.");
		const i = N.create(TEXT, '#cdata-section', 0);
		N.setdata(i, s);
		return wrap(ownedby(i, this));
	}
	createProcessingInstruction(t, d) {
		if (arguments.length < 2) opneeds('createProcessingInstruction', 'Document', 2, arguments.length);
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
		if (arguments.length < 1) opneeds('createAttribute', 'Document', 1, arguments.length);
		name = str(name);
		if (!ATTRNAME.test(name))
			throw badname(name);
		return looseattr(this, null, null, this._xml ? name : lower(name));
	}
	createAttributeNS(ns, qname) { if (arguments.length < 2) opneeds('createAttributeNS', 'Document', 2, arguments.length); return looseattr(this, ...qualified(ns, qname, ATTRNAME)); }
	createEvent(kind) {
		if (arguments.length < 1) opneeds('createEvent', 'Document', 1, arguments.length);
		const C = {event: Event, events: Event, htmlevents: Event, uievent: UIEvent, uievents: UIEvent,
			mouseevent: MouseEvent, mouseevents: MouseEvent, keyboardevent: KeyboardEvent,
			customevent: CustomEvent, messageevent: MessageEvent, focusevent: FocusEvent,
			beforeunloadevent: BeforeUnloadEvent, compositionevent: CompositionEvent, dragevent: DragEvent, hashchangeevent: HashChangeEvent, storageevent: StorageEvent,
			svgevents: Event, textevent: TextEvent, devicemotionevent: DeviceMotionEvent, deviceorientationevent: DeviceOrientationEvent}[lowascii(str(kind))];
		if (C === TextEvent)
			return Object.assign(new TextEvent(KEY), {[UNMADE]: true});
		if (!C)
			throw domerr('NotSupportedError', "The provided event type ('" + kind + "') is invalid.");
		const e = new C('');
		e[UNMADE] = true;
		return e;
	}
	createRange() { const r = new Range(), i = idof(this); i !== 1 && r._set([i, 0], [i, 0]); return r; }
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
		const o = deep !== null && typeof deep === 'object' ? deep : null, reg = cegiven(o, 'importNode');
		if (reg && reg._at && reg._at !== idof(this))
			throw domerr('NotSupportedError', "Failed to execute 'importNode' on 'Document': the page's registry is for the page's document.");
		const c = ownedby(clone(idof(n), o ? !o.selfOnly : !!deep), this);
		if (CUSTOM.size || CESCOPED.size || CEREG.size || otherdocs)
			cemade(c, n.ownerDocument === this ? undefined : this, reg);
		return wrap(c);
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
		const was = n.ownerDocument;
		removenode(idof(n));
		ownedby(idof(n), this);
		if (CONTENTS.has(idof(n)))
			GIVEN.add(idof(n));
		ceadopted(idof(n), was, this);
		if (this === document && N.kind(idof(n)) === ELEMENT)	// (its images are sent for now)
			for (const e of N.name(idof(n)) === 'img' ? [idof(n)] : N.descendants(idof(n), 'name', 'img'))
				imgsource(e) && loosewait(e);
		return n;
	}
	hasFocus() { return idof(this) === 1 || !!this._frame && framefocused(this._frame); }
	getSelection() { return idof(this) === 1 || this._frame ? selof(idof(this)) : null; }
	elementFromPoint(x, y) { twonumbers('elementFromPoint', arguments); return idof(this) === 1 || this._frame ? frompoint(idof(this), x, y) : null; }
	elementsFromPoint(x, y) { twonumbers('elementsFromPoint', arguments); return idof(this) === 1 || this._frame ? allfrompoint(idof(this), x, y) : []; }
	caretPositionFromPoint(x, y, options = undefined) {
		twonumbers('caretPositionFromPoint', arguments);
		if (options !== undefined && options !== null && !isobj(options))
			throw new TypeError("Failed to execute 'caretPositionFromPoint' on 'Document': The provided value is not of type 'CaretPositionFromPointOptions'.");
		const roots = options && options.shadowRoots !== undefined ? [...options.shadowRoots] : [];
		if (!roots.every((r) => r instanceof ShadowRoot))
			throw new TypeError("Failed to execute 'caretPositionFromPoint' on 'Document': Failed to convert value to 'ShadowRoot'.");
		const p = idof(this) === 1 ? caretunder(x, y, roots) : null;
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
	execCommand(c, ui = undefined, v = undefined) {
		const n = editcall(this, 'execCommand', arguments, 1);
		if (v !== undefined && v !== null && n === 'inserthtml')
			v = ttvet('HTML', v, 'Document execCommand', this);
		v = v === undefined ? '' : str(v);
		return n !== null && inframe(idof(this), () => editcmds().exec(n, v));
	}
	queryCommandEnabled(c) { const n = editcall(this, 'queryCommandEnabled', arguments, 1); return n !== null && inframe(idof(this), () => editcmds().enabled(n)); }
	queryCommandIndeterm(c) { const n = editcall(this, 'queryCommandIndeterm', arguments, 1); return n !== null && inframe(idof(this), () => editcmds().indeterm(n)); }
	queryCommandState(c) { const n = editcall(this, 'queryCommandState', arguments, 1); return n !== null && inframe(idof(this), () => editcmds().state(n)); }
	queryCommandSupported(c) { const n = editcall(this, 'queryCommandSupported', arguments, 1); return n !== null && editcmds().supported(n); }
	queryCommandValue(c) { const n = editcall(this, 'queryCommandValue', arguments, 1); return n === null ? '' : inframe(idof(this), () => editcmds().value(n)); }
	exitFullscreen() { return leavefullscreen(); }
	webkitExitFullscreen() { leavefullscreen().catch(() => {}); }
	hasStorageAccess() { return Promise.resolve(true); }
	requestStorageAccess() { return Promise.resolve(); }
	startViewTransition(f = undefined) {
		idof(this);
		const p = Promise.resolve().then(() => f && f());
		return {finished: p, ready: p, updateCallbackDone: p, skipTransition() {}};
	}
	write(...parts) { const s = ttwrite('write', parts); markupopen(this, 'write'); docwrite(s, this); }
	writeln(...parts) { const s = ttwrite('writeln', parts); markupopen(this, 'writeln'); docwrite(s + '\n', this); }
	open() {
		if (arguments.length > 2) {	// (its window's)
			const [url, name, features] = arguments;
			const r = this._frame, at = lowascii(str(name));
			if (r === undefined || r === null)
				return G.open(url, name, features);
			if (at !== '' && at !== '_self')
				return framewin(r).open(url, name, features);
			const u = parseurl(str(url), this.baseURI);
			if (!u)
				throw domerr('SyntaxError', "Failed to execute 'open' on 'Document': Unable to open a window with invalid URL '" + url + "'.");
			framesend(r, serialize(u));
			return framewin(r);
		}
		markupopen(this, 'open');
		return this === document ? this : frameopen(this);	// (one no window has too)
	}
	close() { markupopen(this, 'close'); this === document || frameclose(this); }
	clear() {}
	captureEvents() {}
	releaseEvents() {}
	get applets() { return live(this, 'applets', () => []); }
	replaceChildren(...nodes) { replacekids(idof(this), nodes); }
	append(...nodes) { insertnode(idof(this), nodesof(nodes, idof(this)), 0); }
	prepend(...nodes) { insertnode(idof(this), nodesof(nodes, idof(this)), N.first(idof(this))); }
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
	'fullscreenchange', 'fullscreenerror', 'pointerlockchange', 'securitypolicyviolation']));
handlerprops(Element.prototype, ['fullscreenchange', 'fullscreenerror']);
handlerprops(ShadowRoot.prototype, ['slotchange']);

// the body's colours, by the names a document has for them
for (const [p, q] of [['fgColor', 'text'], ['linkColor', 'link'], ['vlinkColor', 'vLink'], ['alinkColor', 'aLink'], ['bgColor', 'bgColor']])
	defineProperty(Document.prototype, p, {
		get() { const b = this.body; return b && b[q] || ''; },
		set(v) { const b = this.body; if (b) b[q] = v; }, enumerable: true, configurable: true});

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

class XMLDocument extends Document {
	constructor(key, i) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super(KEY, i);
	}
}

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
function headnode(n) {
	return N.kind(n) === COMMENT || N.kind(n) === TEXT && !/\S/.test(N.data(n)) ||
		N.kind(n) === ELEMENT && /^(base|basefont|bgsound|link|meta|noframes|noscript|script|style|template|title)$/.test(N.name(n));
}
function docwrite(s, doc = document) {
	if (doc !== document) {
		if (doc._xml)
			throw domerr('InvalidStateError', "Failed to execute 'write' on 'Document': Only HTML documents support write().");
		return framewrite(doc, s);
	}
	if (nowrites)
		return;
	if (readystate === 'loading' && currentScript && livewrite(idof(currentScript), s))
		return;
	const nodes = N.parse(s);
	if (/<template/i.test(s))	// (what is in one is not the page's: no script of it runs, and nothing is sent for)
		for (const n of nodes)
			if (N.kind(n) === ELEMENT)
				splittemplates(templateholder(n));
	const cs = currentScript ? idof(currentScript) : 0;
	if (readystate === 'loading' && cs && N.parent(cs) && nodes.length) {
		let at = cs, into = N.parent(cs);
		const body = document.body ? idof(document.body) : 0;
		while (WROTE.has(at) && (N.parent(WROTE.get(at)) === into || body && N.parent(WROTE.get(at)) === body))
			into = N.parent(at = WROTE.get(at));
		let next = N.next(at);
		for (const n of nodes) {
			if (body && into !== body && N.name(into) === 'head' && !headnode(n)) {
				// what no head holds ends it: this and all after it, the
				// rest of the head's too, is the body's (HTML 13.2.6.4.4)
				into = body;
				const first = N.first(body);
				while (next) {
					const k = next;
					next = N.next(k);
					N.insert(body, k, first);
				}
				next = N.first(body);
			}
			N.insert(into, n, next), next = N.next(n);
		}
		WROTE.set(cs, nodes[nodes.length - 1]);
		if (/shadowrootmode/i.test(s))
			for (const n of nodes)
				if (N.kind(n) === ELEMENT)
					declareshadows(n);
		mutated(into, 'childList', {added: nodes});
		const l = [];
		for (const n of nodes)
			for (const x of N.kind(n) === ELEMENT ? [n, ...N.descendants(n, 'name', 'script')] : [])
				if (N.name(x) === 'script' && scriptns(x)) {
					(STARTED.delete(x), TOPARSE.add(x), l.push(x));
					if (hidenonces)
						hidenonce(x);
				}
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

// What a script of the page's writes while the page loads goes into the
// parser where the script stands, unfinished tags and all.  The page was
// parsed whole before its scripts ran, so at the first such write the
// parse is taken up again there (html.m's resume), what was made of the
// rest of the page is dropped, and the parser goes on from then a script
// at a time.
let RESUMED = false;
let LIVEAT = 0;	// the script it stands at in a task of its own (step)
let LIVEWAIT = 0;	// one written that is to be fetched: the parser stops there
let LIVEFROM = 0;	// nodes after this are its and have not been looked at (a template is open)
const GONESCRIPTS = new Set();	// the dropped ones
const GONERAN = new Map();	// and those of them that had run, by their markup
function livewrite(cs, s) {
	if (!RESUMED) {
		if (!LIVEAT || cs !== LIVEAT || !N.parent(cs) || docof(cs) !== document || N.parser(0, cs)[0] <= 0)
			return false;
		RESUMED = true;
		dropahead(cs);
	}
	let [r, was] = N.parser(1, cs, s);
	if (r === -2)
		return false;
	livecame(was);
	// what it wrote runs as it is parsed, up to one that must be fetched
	while (r > 0) {
		const x = r, t = scripttype(x);
		TOPARSE.delete(x);
		if (t !== null && putoff(x))
			putoffscript(x);
		else if (t !== null && scriptsrc(x) !== null) {
			if (N.ns(x) === 0 && N.attr(x, 'async') !== null) {
				const e = liveran(x) ? undefined : prepare(x, true);
				if (e)
					launch(e);
			} else {
				TOPARSE.add(LIVEWAIT = x);
				aheadof(s);
				return true;
			}
		} else if (t !== null) {
			const e = prepare(x, true);
			if (e)
				runscript(e, false);
			if (LIVEWAIT)	// (it wrote one)
				return LIVEDONE.push(x), true;
		}
		N.parser(2, x);
		[r, was] = N.parser(3);
		livecame(was);
	}
	return true;
}
// s is not parsed further until a script in it has come: what it names
// is sent for meanwhile, as a browser's preload scanner does
function aheadof(s) {
	const nodes = N.parse(s), inert = (i) => { for (let p = N.parent(i); p; p = N.parent(p)) if (N.name(p) === 'template' && !/^(open|closed)$/i.test(N.attr(p, 'shadowrootmode') || '')) return true; return false; };
	const els = nodes.flatMap((n) => N.kind(n) === ELEMENT ? [n, ...N.descendants(n, 'name', '*')] : []).filter((i) => !inert(i));
	const shadow = (i) => { while (i && N.name(i) !== 'template') i = N.parent(i); return i !== 0; };
	if (els.some((i) => !shadow(i) && N.name(i) === 'meta' && N.name(i) === 'meta' && N.attr(i, 'http-equiv') !== null && !/\*/.test(N.attr(i, 'content') || '')))
		return;	// (what is there may not be asked for by then)
	const b = els.find((i) => N.name(i) === 'base' && N.ns(i) === 0 && N.attr(i, 'href') !== null && !shadow(i)), br = b && !document.querySelector('base[href]') ? parseurl(N.attr(b, 'href').trim(), baseurl()) : null;
	const at = (u) => br ? ((u = parseurl(u.trim(), serialize(br))) ? serialize(u) : null) : resolve(u.trim());
	const media = (i) => !N.attr(i, 'media') || G.matchMedia(N.attr(i, 'media')).matches;
	for (const i of els) {
		const name = N.name(i), html = N.ns(i) === 0;
		if (html && name === 'img' && imgsource(i) && lowascii(N.attr(i, 'loading') || '') !== 'lazy' || name === 'image' && N.ns(i) === 1)
			loosefetch(i);
		else if (html && name === 'link' && /(^|\s)stylesheet(\s|$)/i.test(N.attr(i, 'rel') || '') && !/(^|\s)alternate(\s|$)/i.test(N.attr(i, 'rel')) && N.attr(i, 'disabled') === null &&
		    /^\s*(text\/css\s*(;[^]*)?)?$/i.test(N.attr(i, 'type') || '') && media(i)) {
			const u = at(N.attr(i, 'href') || '');
			if (u)
				sheetgot(u, 0, () => {});
		} else if (html && name === 'link' && preloads(i) && media(i)) {
			const u = at(N.attr(i, 'href') || '');
			if (u)
				preload(i, u);
		} else if (html && name === 'video' && (N.attr(i, 'poster') || '').trim() !== '') {
			const u = at(N.attr(i, 'poster'));
			if (u)
				startfetch('GET', u, IMGFETCH, null, () => {}, 'video');
		} else if (name === 'script' && scriptns(i) && N.attr(i, 'nomodule') === null) {
			const src = scriptsrc(i), t = scripttype(i), u = src !== null && src.trim() !== '' ? at(src) : null;
			if (!u || t === null || cspscript(u, {nonce: nonceof(i), el: wrap(i), integrity: N.attr(i, 'integrity') || '', parser: true}, true))
				continue;
			if (t === 'module')
				fetchmodule(u, '', {creds: lowascii(N.attr(i, 'crossorigin') || '') === 'use-credentials' ? 'include' : 'same-origin', nonce: nonceof(i), asked: u}, N.attr(i, 'integrity') || '');
			else
				prefetch(u, scriptmode(i));
		}
	}
}

function preloads(i) { return /(^|\s)preload(\s|$)/i.test(N.attr(i, 'rel') || '') && /^(image|style|script|font|fetch|track)$/i.test(N.attr(i, 'as') || ''); }
function preload(i, url, done = () => {}) {
	const as = lowascii(N.attr(i, 'as'));
	startfetch('GET', url, as === 'image' ? IMGFETCH : N.attr(i, 'crossorigin') === null ? 'mode no-cors\n' : scriptmode(i), null, done, 'link');
}

const LIVEDONE = [];	// scripts that have run and wrote one that is waited for

// what comes after script cs in the page: to be parsed again
function dropahead(cs) {
	for (let n = cs + 1; n < parsedto; n++) {	// (numbered as they are parsed)
		const p = N.parent(n);
		if (!p || p > cs && p < parsedto)
			continue;
		for (const x of N.kind(n) === ELEMENT ? [n, ...N.descendants(n, 'name', 'script')] : [])
			if (N.name(x) === 'script') {
				if (STARTED.has(x) && !DEFERRED.some((e) => e.i === x) && ![...PENDINGSCRIPTS].some((e) => e.i === x))
					GONERAN.set(liveprint(x), (GONERAN.get(liveprint(x)) || 0) + 1);
				GONESCRIPTS.add(x);
				TOPARSE.delete(x);
			}
		N.remove(n);
	}
	for (const l of [DEFERRED, HELD, INORDER])
		l.splice(0, l.length, ...l.filter((e) => !GONESCRIPTS.has(e.i)));
	for (const e of PENDINGSCRIPTS)
		if (GONESCRIPTS.has(e.i))
			PENDINGSCRIPTS.delete(e);
	FRAMESAHEAD = FRAMESAHEAD.filter((i) => connected(i));
	for (const i of FRAMELOAD.keys())
		if (!connected(i))
			FRAMELOAD.delete(i);
}
const liveprint = (x) => JSON.stringify([N.attr(x, 'src'), N.attr(x, 'type'), N.textof(x)]);
function liveran(x) {	// (an async one that had run before it was dropped)
	const k = GONERAN.size ? GONERAN.get(liveprint(x)) : 0;
	if (!k)
		return false;
	GONERAN.set(liveprint(x), k - 1);
	STARTED.add(x);
	return true;
}

// what the parser has put in the page since node was was the last
function livecame(was) {
	LIVEFROM ||= was;
	TREEGEN++;
	const end = N.parser(6)[1], l = [];
	for (let n = LIVEFROM + 1; n <= end; n++)
		if (N.kind(n) === ELEMENT && N.name(n) === 'template' && N.parser(4, n)[0] > 0)
			return;
	for (let n = LIVEFROM + 1; n <= end; n++) {
		const p = N.parent(n);
		if (p)
			l.push(n);
	}
	const roots = l.filter((n) => N.parent(n) <= LIVEFROM);
	LIVEFROM = 0;
	for (const n of l)
		if (N.name(n) === 'script' && N.kind(n) === ELEMENT && scriptns(n))
			TOPARSE.add(n);
	for (const n of roots)
		if (N.kind(n) === ELEMENT) {
			declareshadows(n);
			cenones(n);
			N.name(n) === 'template' && N.ns(n) === 0 && N.first(n) && !TEMPLATES.has(n) ? splittemplates(templatecontent(n)) : splittemplates(n);
		}
	const here = roots.filter((n) => N.parent(n));
	if (OBSERVERS.length)
		for (const n of l)
			if (N.parent(n) && connected(n))
				mutated(N.parent(n), 'childList', {added: [n], prev: N.prev(n), next: 0});
	if (here.length)
		insertedall(here);
}

// the next script the parser comes to, or undefined at the page's end
function livenext() {
	if (LIVEWAIT) {
		const x = LIVEWAIT;
		LIVEWAIT = 0;
		return x;
	}
	for (const x of LIVEDONE.splice(0))
		N.parser(2, x);
	for (;;) {
		const [r, was] = N.parser(3);
		livecame(was);
		if (r <= 0) {
			RESUMED = false;
			return undefined;
		}
		if (scripttype(r) === null || liveran(r))
			TOPARSE.delete(r);
		else if (putoff(r))
			putoffscript(r);
		else
			return r;
		N.parser(2, r);
	}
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
	unicodeRange: ['unicode-range', 'U+0-10FFFF'], variant: ['font-variant', 'normal'], featureSettings: ['font-feature-settings', 'normal'],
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
		this._src = facevalue(source).replace(/url\(\s*("[^"]*"|'[^']*'|[^"')\s]*)(\s*\)|(?=\s+[-\w]+\())/gi, (m, u, e) => {	// (its modifiers, where it has some, as they are)
			u = resolve(unquote(u)) || '';
			if (this._url === null)
				this._url = u;
			return 'url("' + u.replace(/"/g, '%22') + '"' + e;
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

// whether a style sheet's face was fetched and is not to be had: not
// there, not for this origin, or not what its integrity() says
function facelost(f) {
	const m = /url\(\s*(?:"([^"]*)"|'([^']*)'|([^"')\s]*))/i.exec(f._src);
	return !!m && !!N.computed(1, '\0lost ' + (resolve(m[1] ?? m[2] ?? m[3]) || ''));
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
	forEach(fn, self = undefined) {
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
		if (f === undefined) opneeds('delete', 'FontFaceSet', 1, arguments.length);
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
	check(font) { if (font === undefined) opneeds('check', 'FontFaceSet', 1, arguments.length); return facesfor(font).every((f) => f._css ? !facelost(f) : f._status === 'loaded'); }
}
handlerprops(FontFaceSet.prototype, ['loading', 'loadingdone', 'loadingerror']);
FontFace.prototype[STRICTLATER] = 'loaded';
FontFaceSet.prototype[STRICTLATER] = 'ready';
defineProperty(FontFaceSet.prototype, Symbol.iterator, {value: FontFaceSet.prototype.values, writable: true, configurable: true});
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
	const i = placeid(n);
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
// An attribute is a node with nothing in it, that a range or an iterator
// may be at though the tree has no node for it: a loose one is it.
const ATTRPLACES = new WeakMap();
function placeid(n) {
	if (!(n instanceof Attr))
		return nodeid(n);
	let i = ATTRPLACES.get(n);
	if (!i) {
		ATTRPLACES.set(n, i = N.create(DOCUMENT, '', 0));
		W[i] = n;
	}
	return i;
}
function pointat(n, after) {
	const i = placeid(n), p = N.parent(i);
	if (!p)
		throw domerr('InvalidNodeTypeError', 'the given Node has no parent.');
	return [p, childindex(i) + after];
}

const inup = (i, p) => { for (; i; i = N.parent(i)) if (i === p) return true; return false; };	// (p itself too)
// where a range from [a, ao] to one in b is once what is in it is gone
function emptied(a, b, ao) {
	if (inup(b, a))
		return [a, ao];
	while (!inup(b, N.parent(a)))
		a = N.parent(a);
	return [N.parent(a), childindex(a) + 1];
}
// what is between two points put in into, or dropped (DOM 5.5)
function rangeout(a, ao, b, bo, into, take, keep) {
	const chars = (i) => N.kind(i) === TEXT || N.kind(i) === COMMENT;
	const piece = (i, from, to) => {	// (of a text, or the like)
		if (keep) {
			const c = wrap(i).cloneNode(false);
			c.data = N.data(i).slice(from, to);
			insertnode(into, c, 0);
		}
		if (take)
			replacedata(i, from, to - from, '');
	};
	if (a === b && chars(a))
		return piece(a, ao, bo);
	let top = a;
	while (!inup(b, top))
		top = N.parent(top);
	const below = (i) => { while (N.parent(i) !== top) i = N.parent(i); return i; };
	const first = inup(b, a) ? 0 : below(a), last = inup(a, b) ? 0 : below(b);
	const kids = N.children(top, false), whole = kids.slice(first ? kids.indexOf(first) + 1 : ao, last ? kids.indexOf(last) : bo);
	if (keep && whole.some((i) => N.kind(i) === DOCTYPE))
		throw domerr('HierarchyRequestError', 'A range with a doctype in it has no contents to give.');
	const part = (i, s, so, e, eo) => {
		let c = 0;
		if (keep) {
			c = idof(wrap(i).cloneNode(false));
			insertnode(into, wrap(c), 0);
		}
		if (s !== e || so !== eo)
			rangeout(s, so, e, eo, c, take, keep);
	};
	if (first)
		chars(first) ? piece(a, ao, N.data(a).length) : part(first, a, ao, first, pointlen(first));
	for (const i of whole)
		if (!take)
			insertnode(into, wrap(i).cloneNode(true), 0);
		else if (keep)
			insertnode(into, wrap(i), 0);
		else
			removenode(i);
	if (last)
		chars(last) ? piece(b, 0, bo) : part(last, last, 0, b, bo);
}

function liverange(r) {
	if (RANGES.push(r) > 64)
		RANGES.shift();
	return r;
}

class AbstractRange {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
}
class Range extends AbstractRange {
	#s = [1, 0];
	#e = [1, 0];
	constructor() { super(KEY); liverange(this); }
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
		for (const s of SELECTIONS.values())
			s._changed(this);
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
		this.#s;	// (it is a range, before anything is looked at)
		if (arguments.length < 2) opneeds('setStart', 'Range', 2, arguments.length);
		const p = pointcheck(n, o);
		this._set(p, rootof(p[0]) !== rootof(this.#e[0]) || pointcmp(p[0], p[1], this.#e[0], this.#e[1]) > 0 ? p : this.#e);
	}
	setEnd(n, o) {
		this.#s;
		if (arguments.length < 2) opneeds('setEnd', 'Range', 2, arguments.length);
		const p = pointcheck(n, o);
		this._set(rootof(p[0]) !== rootof(this.#s[0]) || pointcmp(p[0], p[1], this.#s[0], this.#s[1]) < 0 ? p : this.#s, p);
	}
	setStartBefore(n) { this.#s; const p = pointat(n, 0); this.setStart(wrap(p[0]), p[1]); }
	setStartAfter(n) { this.#s; const p = pointat(n, 1); this.setStart(wrap(p[0]), p[1]); }
	setEndBefore(n) { this.#s; const p = pointat(n, 0); this.setEnd(wrap(p[0]), p[1]); }
	setEndAfter(n) { this.#s; const p = pointat(n, 1); this.setEnd(wrap(p[0]), p[1]); }
	selectNode(n) { this.#s; this._set(pointat(n, 0), pointat(n, 1)); }
	selectNodeContents(n) { const i = placeid(n); pointcheck(n, 0); this._set([i, 0], [i, pointlen(i)]); }
	collapse(tostart = false) { if (tostart) this._set(this.#s, this.#s); else this._set(this.#e, this.#e); }
	cloneRange() { const r = new Range(); r.#s = this.#s; r.#e = this.#e; return liverange(r); }
	detach() { this.#s; }
	comparePoint(n, o) {
		if (arguments.length < 2) opneeds('comparePoint', 'Range', 2, arguments.length);
		const [a, ao, b, bo] = this._points();
		if (rootof(placeid(n)) !== rootof(a))
			throw domerr('WrongDocumentError', 'the node is not in the range\'s tree');
		const [i, k] = pointcheck(n, o);
		return pointcmp(i, k, a, ao) < 0 ? -1 : pointcmp(i, k, b, bo) > 0 ? 1 : 0;
	}
	isPointInRange(n, o) { if (arguments.length < 2) opneeds('isPointInRange', 'Range', 2, arguments.length); return rootof(placeid(n)) === rootof(this.#s[0]) && this.comparePoint(n, o) === 0; }
	intersectsNode(n) {
		const i = placeid(n), [a, ao, b, bo] = this._points();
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
		how &= 0xffff;
		if (how < 4 && rootof(a) !== rootof(c))
			throw domerr('WrongDocumentError', 'the two ranges are not in one tree');
		switch (how) {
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
	toString() { return W[this.#s[0]] instanceof Attr ? '' : this._pieces().map(([i, f, t]) => N.kind(i) === TEXT ? N.data(i).slice(f, t) : '').join(''); }
	// its content in a fragment, taken out of the tree (take) or copied,
	// or taken out and dropped (DOM 5.5: extract, clone, delete)
	_contents(take, keep) {
		this._touch();
		const [a, ao, b, bo] = this._points(), f = document.createDocumentFragment();
		if (otherdocs)
			ownedby(idof(f), docof(a));
		if (a === b && ao === bo)
			return f;
		const at = take ? emptied(a, b, ao) : null;
		rangeout(a, ao, b, bo, idof(f), take, keep);
		if (at)
			this._set(at, at);
		return f;
	}
	_touch() {	// (one that is used is among the last few there are)
		const k = RANGES.indexOf(this);
		if (k >= 0 && k < RANGES.length - 1)
			RANGES.push(RANGES.splice(k, 1)[0]);
		else if (k < 0)
			liverange(this);
	}
	cloneContents() { return this._contents(false, true); }
	extractContents() { return this._contents(true, true); }
	deleteContents() { this._contents(true, false); }
	insertNode(n) {
		if (arguments.length < 1) opneeds('insertNode', 'Range', 1, arguments.length);
		const no = (why) => domerr('HierarchyRequestError', "Failed to execute 'insertNode' on 'Range': " + why);
		if (n instanceof Attr)
			throw no("Nodes of type 'Attr' may not be inserted inside nodes of any type.");
		const c = nodeid(n), [a, ao] = this._points(), text = N.kind(a) === TEXT;
		if (N.kind(a) === COMMENT || text && !N.parent(a) || a === c || W[a] instanceof Attr)
			throw no('The node may not be put where the range starts.');
		this._touch();
		let ref = text ? a : N.children(a, false)[ao] || 0;
		const p = ref ? N.parent(ref) : a;
		mayinsert(p, c, ref);
		if (text)
			ref = idof(wrap(a).splitText(ao));
		if (ref === c)
			ref = N.next(c);
		if (N.parent(c))
			removenode(c);
		const to = (ref ? childindex(ref) : pointlen(p)) + (isfragment(c) ? pointlen(c) : 1);
		insertnode(p, n, ref);
		if (this.collapsed)
			this._set(this.#s, [p, to]);
	}
	expand(unit = '') { expandrange(this, unit); }
	surroundContents(n) {
		if (arguments.length < 1) opneeds('surroundContents', 'Range', 1, arguments.length);
		if (!(n instanceof Node))
			throw new TypeError("Failed to execute 'surroundContents' on 'Range': parameter 1 is not of type 'Node'.");
		const [a, , b] = this._points(), up = (i) => { const s = new Set(); for (; i; i = N.parent(i)) s.add(i); return s; };
		const l = up(a), r = up(b);
		if ([...l].some((i) => !r.has(i) && N.kind(i) !== TEXT) || [...r].some((i) => !l.has(i) && N.kind(i) !== TEXT))
			throw domerr('InvalidStateError', "Failed to execute 'surroundContents' on 'Range': The Range has partially selected a non-Text node.");
		if (!(n instanceof Attr) && (N.kind(idof(n)) === DOCUMENT || N.kind(idof(n)) === DOCTYPE))
			throw domerr('InvalidNodeTypeError', `Failed to execute 'surroundContents' on 'Range': The node provided is of type '${n.nodeName}', which is invalid for this method.`);
		const f = this.extractContents();
		while (n.firstChild)
			n.removeChild(n.lastChild);
		this.insertNode(n);
		n.appendChild(f);
		this.selectNode(n);
	}
	getClientRects() {
		if (this.collapsed && this.startContainer instanceof Text) {
			// a caret's place: the edge of the character it is before, or after
			const i = idof(this.startContainer), o = this.startOffset, n = N.data(i).length, [, , sx, sy] = scrolledview();
			if (N.ns(N.parent(i)) === 1)
				return new DOMRectList(KEY, []);
			let v = o < n ? N.textrects(i + ' ' + o + ' ' + (o + 1), false) : [], x = v[0];
			if (!v.length && o > 0)
				(v = N.textrects(i + ' ' + (o - 1) + ' ' + o, false), x = v[0] + v[2]);
			return new DOMRectList(KEY, v.length ? [new DOMRect(x - sx, v[1] - sy, 0, v[3])] : []);
		}
		const r = [], ps = this._pieces().filter((p) => {
			const s = N.kind(p[0]) === TEXT && N.ns(N.parent(p[0])) === 1 ? svgtextrects(...p) : null;
			return s ? (r.push(...s), false) : true;
		});
		const v = N.textrects(ps.map((p) => p.join(' ')).join(' '), false), [, , sx, sy] = N.viewport();
		for (let k = 0; k + 3 < v.length; k += 4)
			r.push(new DOMRect(v[k] - sx, v[k+1] - sy, v[k+2], v[k+3]));
		return new DOMRectList(KEY, r);
	}
	getBoundingClientRect() {
		return rectround(this.getClientRects());
	}
	createContextualFragment(html) {
		opneeds('createContextualFragment', 'Range', 1, arguments.length);
		const tf = ttparsed(html, 'Range createContextualFragment', null, docofid(this._points()[0]), true);
		if (tf)
			return tf;
		html = ttvet('HTML', html, 'Range createContextualFragment');
		let i = this._points()[0];
		if (N.kind(i) !== ELEMENT && N.kind(i) !== DOCUMENT)
			i = N.parent(i);
		const f = i ? docof(i).createDocumentFragment() : new DocumentFragment();
		// (XML has the html, head and body it is given; what is in them is what is wanted)
		const bare = (l) => l.flatMap((n) => N.kind(n) === ELEMENT && N.ns(n) === 0 && ['html', 'head', 'body'].includes(N.name(n)) ? bare(N.children(n, false)) : [n]);
		const l = i ? fragparse(html, i, N.kind(i) !== ELEMENT || N.ns(i) === 0 && N.name(i) === 'html' ? 'body' : undefined) : fragparsed(html, 'body');
		for (const n of i && isxml(i) ? bare(l) : l)
			N.insert(idof(f), n, 0);
		for (const s of select(idof(f), 'script', true))
			STARTED.delete(s);
		return f;
	}
}
for (const [k, v] of [['START_TO_START', 0], ['START_TO_END', 1], ['END_TO_END', 2], ['END_TO_START', 3]])
	for (const o of [Range, Range.prototype])
		defineProperty(o, k, {value: v, enumerable: true});

// Each document shown has a selection of its own (Selection API 3), made
// when first asked for: SELECTION is the one of the document worked on
// now, the page's but while a command or a key is a frame's (inframe).
let SELECTION;
const selof = (d) => { let s = SELECTIONS.get(d); if (!s) SELECTIONS.set(d, s = new Selection(KEY, d)); return s; };
const selected = () => { for (const s of SELECTIONS.values()) if (s.rangeCount) return true; return false; };
const showndoc = (i) => framedoc(i) || (connected(i) ? 1 : 0);	// the document i is in, of those shown
function inframe(d, f) {
	const was = [SELECTION, EDITED];
	[SELECTION, EDITED] = [selof(d), wrap(d)];
	try { return f(); } finally { [SELECTION, EDITED] = was; }
}

// ranges that stay as they were made (DOM 5.2)
// A range of a text control's value (createValueRange, the Opaque Range
// draft).  It moves with what is typed and with setRangeText as a range
// moves in a text (DOM 4.10, replace data); a value set whole, or by
// something that does not say what of it changed, takes it to the start.
const VALUERANGES = new Map();	// control -> its ranges
class OpaqueRange extends AbstractRange {
	#i;	// 0: disconnected
	#s;
	#e;
	#was;	// the value it is a range of
	constructor(key, i, s, e, v) {
		super(key);
		this.#i = i;
		this.#s = s;
		this.#e = e;
		this.#was = v;
		const l = VALUERANGES.get(i);
		l ? l.push(this) : VALUERANGES.set(i, [this]);
	}
	#now() {
		if (this.#i && wrap(this.#i).value !== this.#was) {
			this.#was = wrap(this.#i).value;
			this.#s = this.#e = 0;
		}
	}
	_edited(old, at, gone, put) {	// of old, gone from at were replaced by put
		if (old === this.#was) {
			const go = (o) => o <= at ? o : o <= at + gone ? at : o + put - gone;
			this.#s = go(this.#s);
			this.#e = go(this.#e);
			this.#was = wrap(this.#i).value;
		} else
			this.#now();

		HIGHLIGHTS.size && highlighted();
	}
	_pieces() {
		this.#now();
		return this.#i && this.#s < this.#e ? valuepieces(this.#i, this.#s, this.#e) : [];
	}
	get startContainer() { return this.#i, undefined; }
	get endContainer() { return this.#i, undefined; }
	get startOffset() { this.#now(); return this.#s; }
	get endOffset() { this.#now(); return this.#e; }
	get collapsed() { this.#now(); return this.#s === this.#e; }
	getClientRects() { return new DOMRectList(KEY, piecerects(this._pieces())); }
	getBoundingClientRect() {
		const l = this.getClientRects();
		if (l.length || !this.#i || this.#s !== this.#e || !N.box(this.#i)[0])
			return rectround(l);
		// a caret's: the edge of the character it is before, or after on its line
		const v = this.#was, o = this.#s, edge = (a) => piecerects(valuepieces(this.#i, a, a + 1))[0];
		const next = o < v.length && v[o] !== '\n' ? edge(o) : null, last = !next && o > 0 && v[o-1] !== '\n' ? edge(o - 1) : null;
		if (next || last)
			return new DOMRect(next ? next.left : last.right, (next || last).top, 0, (next || last).height);
		const b = wrap(this.#i).getBoundingClientRect(), px = (k) => parseFloat(N.computed(this.#i, k)) || 0;
		const h = px('line-height') || px('font-size') * 1.2, y = b.top + px('border-top-width') + px('padding-top') + h * v.slice(0, o).split('\n').length - h;
		return new DOMRect(b.left + px('border-left-width') + px('padding-left'), y, 0, Math.min(h, b.height) || h);
	}
	disconnect() {
		if (!this.#i)
			return;
		const l = VALUERANGES.get(this.#i).filter((r) => r !== this);
		l.length ? VALUERANGES.set(this.#i, l) : VALUERANGES.delete(this.#i);
		this.#i = this.#s = this.#e = 0;
		HIGHLIGHTS.size && highlighted();
	}
}
const valueedited = (i, old, at, gone, put) => { for (const r of VALUERANGES.get(i) || []) r._edited(old, at, gone, put); };
const valuesgone = (i) => { for (const r of VALUERANGES.get(i) || []) r.disconnect(); };
// characters s to e of control i's value, as the tree has them: [node, from, to]
function valuepieces(i, s, e) {
	if (N.name(i) === 'input')
		return [[i, s, e]];
	const l = [];
	for (const c of N.children(i, false)) {
		if (N.kind(c) !== TEXT)
			continue;
		const n = N.data(c).length;
		if (s < n && e > 0)
			l.push([c, Math.max(s, 0), Math.min(e, n)]);
		s -= n;
		e -= n;
	}
	return l;
}
function piecerects(l) {
	if (!l.length)
		return [];
	const v = N.textrects(l.map((p) => p.join(' ')).join(' '), false), [, , sx, sy] = N.viewport(), r = [];
	for (let k = 0; k + 3 < v.length; k += 4)
		r.push(new DOMRect(v[k] - sx, v[k+1] - sy, v[k+2], v[k+3]));
	return r;
}
function rectround(l) {
	if (l.length === 0)
		return new DOMRect(0, 0, 0, 0);
	l = [...l];
	const x = Math.min(...l.map((r) => r.left)), y = Math.min(...l.map((r) => r.top));
	return new DOMRect(x, y, Math.max(...l.map((r) => r.right)) - x, Math.max(...l.map((r) => r.bottom)) - y);
}
class StaticRange extends AbstractRange {
	#p;
	constructor(init) {
		super(KEY);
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

// (a boundary point is asked of either as AbstractRange's)
{
	const of = (C, k) => { const d = Object.getOwnPropertyDescriptor(C.prototype, k); delete C.prototype[k]; return d.get; };
	for (const k of ['startContainer', 'startOffset', 'endContainer', 'endOffset', 'collapsed']) {
		const live = of(Range, k), still = of(StaticRange, k);
		defineProperty(AbstractRange.prototype, k, getter(k, function () { return (this instanceof StaticRange ? still : live).call(this); }));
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
		N.textrects(l.map(([name, h]) => '@' + name + ' ' + united([...h].flatMap((r) => r instanceof OpaqueRange || rootof(idof(r.startContainer)) === 1 ? r._pieces() : []))).join('') || '@', true);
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
class Highlight {
	#l = new Set();
	#priority = 0;
	#type = 'highlight';
	constructor(...ranges) {
		for (const r of ranges)
			this.add(r);
	}
	get size() { return this.#l.size; }
	has(r) { opneeds('has', 'Highlight', 1, arguments.length); return this.#l.has(r); }
	forEach(f, self = undefined) {
		if (typeof f !== 'function')
			throw new TypeError("Failed to execute 'forEach' on 'Highlight': parameter 1 is not of type 'Function'.");
		for (const [k, v] of this.#l.entries())
			f.call(self, v, k, this);
	}
	entries() { return this.#l.entries(); }
	keys() { return this.#l.keys(); }
	values() { return this.#l.values(); }
	get priority() { return this.#priority; }
	set priority(v) { this.#priority = v | 0; highlighted(); }
	get type() { return this.#type; }
	set type(v) {
		if (['highlight', 'spelling-error', 'grammar-error'].includes(v))
			this.#type = v;
		highlighted();
	}
	add(r) {
		if (!(r instanceof AbstractRange))
			throw new TypeError("Failed to execute 'add' on 'Highlight': parameter 1 is not of type 'AbstractRange'.");
		this.#l.add(r);
		highlighted();
		return this;
	}
	delete(r) { opneeds('delete', 'Highlight', 1, arguments.length); highlighted(); return this.#l.delete(r); }
	clear() { highlighted(); this.#l.clear(); }
}
class HighlightRegistry {
	#m = new Map();
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	get size() { return this.#m.size; }
	has(name) { opneeds('has', 'HighlightRegistry', 1, arguments.length); return this.#m.has(str(name)); }
	get(name) { opneeds('get', 'HighlightRegistry', 1, arguments.length); return this.#m.get(str(name)); }
	forEach(f, self = undefined) {
		if (typeof f !== 'function')
			throw new TypeError("Failed to execute 'forEach' on 'HighlightRegistry': parameter 1 is not of type 'Function'.");
		for (const [k, v] of this.#m.entries())
			f.call(self, v, k, this);
	}
	entries() { return this.#m.entries(); }
	keys() { return this.#m.keys(); }
	values() { return this.#m.values(); }
	set(name, h) {
		if (!(h instanceof Highlight))
			throw new TypeError("Failed to execute 'set' on 'HighlightRegistry': parameter 2 is not of type 'Highlight'.");
		name = str(name);
		this.#m.set(name, h);
		highlighted();
		return this;
	}
	delete(name) { opneeds('delete', 'HighlightRegistry', 1, arguments.length); highlighted(); return this.#m.delete(str(name)); }
	clear() { highlighted(); this.#m.clear(); }
	// (CSS Custom Highlight 5.2) what is painted at a point, the topmost first
	highlightsFromPoint(x, y, o = {}) {
		opneeds('highlightsFromPoint', 'HighlightRegistry', 2, arguments.length);
		twonumbers('highlightsFromPoint', arguments, 'HighlightRegistry');
		if (o !== null && !isobj(o))
			throw new TypeError("Failed to execute 'highlightsFromPoint' on 'HighlightRegistry': The provided value is not of type 'HighlightsFromPointOptions'.");
		const known = o && o.shadowRoots ? [...o.shadowRoots] : [], at = [];
		if (known.some((r) => !(r instanceof ShadowRoot)))
			throw new TypeError("Failed to execute 'highlightsFromPoint' on 'HighlightRegistry': Failed to convert value to 'ShadowRoot'.");
		const seen = (i) => {	// in the document, or a shadow tree the caller has
			for (let r; (r = rootof(i)) !== 1; )
				if (!(i = hostid(r)) || !known.includes(wrap(r)))
					return false;
			return true;
		};
		let k = 0;
		for (const h of this.values()) {
			k++;
			const ranges = [...h].filter((r) => {
				const l = r._pieces();
				return l.length !== 0 && seen(l[0][0]) && piecerects(l).some((b) => x >= b.left && x < b.right && y >= b.top && y < b.bottom);
			});
			if (ranges.length)
				at.push([h, k, ranges]);
		}
		return at.sort((a, b) => b[0].priority - a[0].priority || b[1] - a[1]).map(([highlight, , ranges]) => ({highlight, ranges}));
	}
}
for (const [C, k] of [[Highlight, 'values'], [HighlightRegistry, 'entries']])
	defineProperty(C.prototype, Symbol.iterator, {value: C.prototype[k], writable: true, configurable: true});
defineProperty(Highlight.prototype, 'keys', {value: Highlight.prototype.values, writable: true, enumerable: true, configurable: true});
const HIGHLIGHTS = new HighlightRegistry(KEY);

class Selection {
	#r = null;
	#c = null;	// its start and end where one is in a shadow tree: the range, which cannot say so, is at its end
	#back = false;	// its focus is its start
	#told = false;
	#d;	// its document
	constructor(key, d = 1) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		this.#d = d;
	}
	_in(i) {	// i in its document, or a shadow tree there
		for (let r; (r = rootof(i)) !== this.#d; )
			if (!(i = hostid(r)))
				return false;
		return true;
	}
	// the range is the selection's and has changed (or the selection
	// has): shown, and the page told once this task is done
	_changed(r) {
		if (r) {
			if (r !== this.#r)
				return;
			this.#c = null;
			if (!this._in(r._points()[0]))	// (taken out of the document: it is the selection's no more)
				this.#r = null;
		}
		this._show();
		cvnow();
		if (this.#told)
			return;
		this.#told = true;
		settimer(() => { this.#told = false; if (W[this.#d]) fire(W[this.#d], 'selectionchange', {}); }, 0, [], false);
	}
	_show() {
		showcaret();
		const l = !this.#r ? [] : SHADOWS.length ? flatpieces(...(this.#c || this.#r._points())) : this.#r._pieces();
		if (l.length || this.#d === 1)
			N.textrects(l.map((p) => p.join(' ')).join(' '), true);
		else if (W[this.#d]._frame)
			N.textrects('', true, this.#d);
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
		if (this.#r || !(r instanceof Range) || rootof(r._points()[0]) !== this.#d)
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
		if (this._in(i))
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
		if (!this._in(nodeid(n)))	// (first, whatever the offset is)
			return;
		this._need();
		const [i, k] = pointcheck(n, o), [a, ao] = this._ends();
		this._put(a, ao, i, k);
	}
	setBaseAndExtent(a, ao, b, bo) {
		this._args(arguments, 4, 'setBaseAndExtent');
		const p = pointcheck(a, ao), q = pointcheck(b, bo);
		if (this._in(p[0]) && this._in(q[0]))
			this._put(p[0], p[1], q[0], q[1]);
	}
	selectAllChildren(n) {
		this._args(arguments, 1, 'selectAllChildren');
		const i = nodeid(n);
		pointcheck(n, 0);
		if (this._in(i))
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
			inframe(this.#d, () => selmove(alter, dir, unit, true));
	}
	deleteFromDocument() { if (this.#r) this.#r.deleteContents(); }
	containsNode(n, partly = false) {
		this._args(arguments, 1, 'containsNode');
		if (!this.#r)
			return false;
		if (partly)
			return this.#r.intersectsNode(n);
		const i = nodeid(n), p = N.parent(i), [a, ao, b, bo] = this.#r._points();
		if (!p || rootof(i) !== this.#d)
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
		if (!this.#c && this.#r.collapsed)
			return '';
		const top = this.#c ? 0 : idof(this.#r.commonAncestorContainer);
		if (top && rootof(top) === docofid(top))
			return N.computed(top, '\u0000rangetext ' + this.#r._pieces().filter(([i]) => !inertat(N.parent(i)) && !(cvskips(i) & 1)).map((p) => p.join(' ')).join(' ') + ' ');
		const cased = new Map(), dead = new Map();
		return (this.#c ? flatpieces(...this.#c) : this.#r._pieces()).map(([i, f, t]) => {
			if (N.kind(i) !== TEXT)
				return '';
			const s = N.data(i), p = N.parent(i);
			if (!dead.has(p))
				dead.set(p, p !== 0 && inertat(p) || (cvskips(i) & 1) !== 0);
			if (dead.get(p))
				return '';
			if (!cased.has(p))
				cased.set(p, p !== 0 && N.kind(p) === ELEMENT && N.computed(p, 'text-transform') !== 'none');
			if (!cased.get(p))
				return s.slice(f, t);
			const w = N.computed(p, '\u0000transformed ' + s);
			return (w.length === s.length ? w.slice(f, t) : N.computed(p, '\u0000transformed ' + s.slice(f, t)));
		}).join('');
	}
}
SELECTION = selof(1);

// (a function with no prototype, which makes nothing: Web IDL 3.8)
const NodeFilter = {NodeFilter() { throw new TypeError('Illegal constructor'); }}.NodeFilter;
constants({FILTER_ACCEPT: 1, FILTER_REJECT: 2, FILTER_SKIP: 3, SHOW_ALL: 0xffffffff,
	SHOW_ELEMENT: 1, SHOW_ATTRIBUTE: 2, SHOW_TEXT: 4, SHOW_CDATA_SECTION: 8, SHOW_ENTITY_REFERENCE: 16, SHOW_ENTITY: 32, SHOW_PROCESSING_INSTRUCTION: 64,
	SHOW_COMMENT: 128, SHOW_DOCUMENT: 256, SHOW_DOCUMENT_TYPE: 512, SHOW_DOCUMENT_FRAGMENT: 1024, SHOW_NOTATION: 2048}, NodeFilter);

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
	if (!isnode(root) && !(root instanceof Attr))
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
// where each is: its reference node to those that are there (thousands
// of a page's done with, each asked at every removal, were its time),
// and those now going on, that are elsewhere too
const ITERSAT = new Map(), ITERSON = new Set();
function iterat(it, i) {
	if (it._i === i)
		return;
	iteroff(it);
	const s = ITERSAT.get(it._i = i);
	s ? s.add(it) : ITERSAT.set(i, new Set([it]));
}
function iteroff(it) {
	const s = ITERSAT.get(it._i);
	if (s && s.delete(it) && !s.size)
		ITERSAT.delete(it._i);
	it._i = 0;
}
function itersin(n) {	// n is about to be taken out, with what is in it
	const l = new Set(ITERSON);
	for (let i = n; i; i = nextin(i, n))
		for (const it of ITERSAT.get(i) || [])
			l.add(it);
	for (const it of l)
		it._leaving(n);
}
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
		hidden(this, {_ref: this._root, _before: true, _at: null, _i: 0});
		iterat(this, placeid(this._ref));
		if (ITERATORS.push(this) > 8192)
			iteroff(ITERATORS.shift());
	}
	get root() { return this._root; }
	get whatToShow() { return this._what; }
	get filter() { return this._filter; }
	get referenceNode() { return this._ref; }
	get pointerBeforeReferenceNode() { return this._before; }
	_go(on) {
		if (FILTERING.has(this))
			throw domerr('InvalidStateError', "Failed to execute '" + (on ? 'nextNode' : 'previousNode') + "' on 'NodeIterator': its filter is being asked already.");
		const r = placeid(this._root);
		let i = placeid(this._ref), before = this._before;
		for (;;) {
			if (before !== on)
				i = on ? nextin(i, r) : previn(i, r);
			else
				before = !on;
			if (!i)
				return null;
			const n = wrap(i);
			let r1;
			this._at = [i, before];	// (what its filter takes out moves this too)
			ITERSON.add(this);
			try { r1 = filtered(this, n); } finally { [i, before] = this._at; this._at = null; ITERSON.delete(this); }
			if (r1 === 1) {
				this._ref = wrap(i);
				iterat(this, i);
				this._before = before;
				return n;
			}
		}
	}
	nextNode() { return this._go(true); }
	previousNode() { return this._go(false); }
	detach() {}
	_leaving(n) {	// n is about to be taken out (DOM 6.1's pre-removal steps)
		const r = placeid(this._root);
		if (n === r)
			return;
		const moved = (k, before) => {
			for (let p = k; p !== n; p = N.parent(p))
				if (!p || p === r)
					return [k, before];
			const x = before ? nextpast(n, r) : 0;
			return x ? [x, true] : [previn(n, r), false];
		};
		if (this._at)
			this._at = moved(...this._at);
		const [k, before] = moved(placeid(this._ref), this._before);
		this._ref = wrap(k);
		iterat(this, k);
		this._before = before;
	}
}

// ---- timers ----

const TIMERS = new Map();
let timerid = 0;

function settimer(f, ms, args, repeat) {
	const id = ++timerid;
	if (typeof f !== 'function') {
		const src = ttvet('Script', f, (INWORKER ? 'WorkerGlobalScope ' : 'Window ') + (repeat ? 'setInterval' : 'setTimeout'));
		if (CSPS.length && evalblocked(src))
			return 0;
		const by = N.referrer();	// (whose import() in it is)
		f = () => { const [bad, v] = N.eval(src, pageurl, by); if (bad) report(v); };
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
		for (const f of FINGERS.values())
			if (f.scrolls)	// (held still, it has not done)
				return scrollends(i);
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
// whether the parser is to have come to node i before anything is made of it
const ahead = (i) => readystate === 'loading' && (!lastparsed || yettocome(i));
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
	for (const i of RENDERHELD)
		if (connected(i) && blocksrender(i))
			return true;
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
		if (!now.has(i) && (!element(i) || !connected(i) || N.rects(i).length && !/^auto/.test(N.computed(i, 'contain-intrinsic-width')) && !/^auto/.test(N.computed(i, 'contain-intrinsic-height')) && N.computed(i, 'content-visibility') !== 'auto')) {
			REMEMBERED.delete(i);
			if (element(i))
				N.delattr(i, '\0rem');
		}
	for (const i of now) {
		if (!i || !connected(i) || !N.rects(i).length || N.computed(i, 'display') === 'inline' && !N.elscroll(i, 0, 0, false))
			continue;
		const cv = N.computed(i, 'content-visibility');
		if (cv === 'hidden' || N.attr(i, '\0cvs') !== null)
			continue;
		const px = (p) => parseFloat(N.computed(i, p)) || 0;
		const w = Math.max(0, clientsize(i, 3) - px('padding-left') - px('padding-right')), h = Math.max(0, clientsize(i, 4) - px('padding-top') - px('padding-bottom'));
		const [aw, ah] = ['width', 'height'].map((a) => cv === 'auto' || N.computed(i, 'contain-intrinsic-' + a).startsWith('auto'));	// (-1: not remembered)
		const v = N.computed(i, 'writing-mode').startsWith('horizontal') ? (aw ? w : -1) + ' ' + (ah ? h : -1) : (ah ? h : -1) + ' ' + (aw ? w : -1);
		if (N.attr(i, '\0rem') !== v)
			N.setattr(i, '\0rem', v);
		REMEMBERED.add(i);
	}
}
// whether what i is in skips its contents, by content-visibility: 1
// hidden, 2 auto and far from the view
function cvskips(i) { return +N.computed(i, '\0skips'); }
// Which elements of content-visibility: auto are of use to the user (CSS
// Contain 2 4.2): within half a viewport of it, or holding what has the
// focus; each is told when it first is or is not, and when that changes
const CVSTATE = new Map();
// (what has just had the focus or been selected is of use at once)
const cvnow = () => { if (CVSTATE.size) cvauto(); };
function cvauto() {
	const l = N.computed(1, '\0cvautos');
	if (l === '' && !CVSTATE.size)
		return;
	const now = new Set(l.trim().split(' ').map(Number));
	for (const i of CVSTATE.keys())
		if (!now.has(i)) {
			CVSTATE.delete(i);
			if (element(i))
				N.delattr(i, '\0cvs');
		}
	const [vw, vh, sx, sy] = scrolledview(), a = document.activeElement, tell = [];
	const anch = N.computed(1, '\0anchused').split(' ').filter((n) => +n && element(+n)).map((n) => wrap(+n));	// (what places something else is of use too)
	for (const i of now) {
		if (!i || !connected(i) || loading && lastparsed && i > lastparsed && i < parsedto)	// (the parser has not come to it, as far as the scripts know)
			continue;
		const [shown, x, y, w, h] = seenbox(i);
		if (!shown)
			continue;
		const skipped = !(x - sx <= vw * 1.5 && x + w - sx >= -vw / 2 && y - sy <= vh * 1.5 && y + h - sy >= -vh / 2 || a && a !== document.body && wrap(i).contains(a) || anch.some((e) => wrap(i).contains(e)) ||
			SELECTION && SELECTION.rangeCount && !SELECTION.isCollapsed && SELECTION.getRangeAt(0).intersectsNode(wrap(i)) ||
			toplayers && (toplayered(i) || N.descendants(i, 'name', '*').some(toplayered)));
		if (CVSTATE.get(i) !== skipped) {
			CVSTATE.set(i, skipped);
			if (skipped)
				N.setattr(i, '\0cvs', '');
			else
				N.delattr(i, '\0cvs');
			tell.push([wrap(i), skipped]);
		}
	}
	cvtell(tell);
}
// what i is in is no longer skipped: it is to be scrolled to
function cvshow(i) {
	const tell = [];
	if (CVSTATE.size)
		for (let p = flatup(i); p; p = flatup(p))
			if (CVSTATE.get(p) === true) {
				CVSTATE.set(p, false);
				N.delattr(p, '\0cvs');
				tell.push([wrap(p), false]);
			}
	cvtell(tell);
}
function cvtell(tell) {
	for (const [e, skipped] of tell)
		queuetask(() => fire(e, 'contentvisibilityautostatechange', {bubbles: true, skipped}, ContentVisibilityAutoStateChangeEvent));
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
	if (overin && lastat && !downat) {	// (what has come under it since)
		const [, , sx, sy] = N.viewport(), e = document.elementFromPoint(lastat[0] - sx, lastat[1] - sy);
		boundary(e ? idof(e) : 0, {...pointinit(lastat[0], lastat[1], 0), detail: 0});
	}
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
	if ((MQLS.size !== 0 || FRAMEDOCS.size !== 0) && mqlgen !== N.gen())
		mediareport();
	if (sc.length)
		N.drain();
	const again = N.gen() !== gen0;	// (what they changed may scroll again: told of at the next)
	if (snapgen !== N.gen() && rootel() && N.computed(rootel(), '\0settling') !== '1') {	// (the window rests at a snap position whatever has moved, Scroll Snap 1 6.2; not one a person is scrolling, which this took back)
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
	cvauto();
	remember();	// (before those who watch sizes are told: contain-intrinsic-size/auto-008)
	observe();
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
var sizesheard = false;	// a script listens for what a frame's size changes (framesized)
// after each task (jsdom.b): the document changed, styles with it, and
// what is to go from one value to another begins
function changed() {
	if (validasked)
		validstyles(0);
	if (N.gen() !== framegen && (watching() || moving || maymove || sizesheard || (moving = motions0()) || N.computed(1, '\0cvany') === '1') || smilon && N.gen() !== smilgen && smilany())
		atframe();
}

function cancelAnimationFrame(id) {
	rafs = rafs.filter(([k]) => k !== id);
}

// ---- storage ----

const STORES = new WeakMap();	// a Storage's: {m, use, changed, size}
const STORAGEROOM = 5 * 1024 * 1024;
const storeof = (o) => { const s = isobj(o) && STORES.get(o); if (!s) throw nobrand(); s.use(); return s; };
class Storage {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	get length() { return storeof(this).m.size; }
	key(index) {
		const s = storeof(this);
		opneeds('key', 'Storage', 1, arguments.length);
		let n = index >>> 0;
		for (const k of s.m.keys())
			if (n-- === 0)
				return k;
		return null;
	}
	getItem(key) { const s = storeof(this); opneeds('getItem', 'Storage', 1, arguments.length); key = str(key); return s.m.has(key) ? s.m.get(key) : null; }
	setItem(key, value) { const s = storeof(this); opneeds('setItem', 'Storage', 2, arguments.length); storeset(s, str(key), str(value)); }
	removeItem(key) { const s = storeof(this); opneeds('removeItem', 'Storage', 1, arguments.length); storedel(s, str(key)); }
	clear() { const s = storeof(this), n = s.m.size; s.m.clear(); s.size = 0; s.changed && s.changed(); n && storetold(s, null, null, null); }
}
// the other windows of the page's origin are told what one has changed
// (HTML 12.2.1): its frames, and the page itself if a frame did it
function storetold(s, key, oldValue, newValue) {
	if (FRAMEDOCS.size === 0)
		return;
	const by = running(), init = {key, oldValue, newValue, url: by && by.doc ? by.doc.URL : pageurl, storageArea: s.self};
	const hears = (t) => { const m = LISTENERS.get(t), l = m && m.get('storage'); return !!(l && l.length) || !!handlerof(t, 'storage'); };
	for (const r of [null, ...new Set(FRAMEDOCS.values())])
		if (r !== by && hears(r ? r.heard : G))
			queuetask(() => { r && r.gone || fire(r ? r.heard : G, 'storage', init, StorageEvent); });
}
function storeset(s, k, v) {
	const old = s.m.get(k);
	if (old === v)
		return;
	s.size ??= [...s.m].reduce((n, [a, b]) => n + a.length + b.length, 0);
	const size = s.size + v.length + (old === undefined ? k.length : -old.length);
	if (size > STORAGEROOM && size > s.size)
		throw domerr('QuotaExceededError', `Failed to execute 'setItem' on 'Storage': Setting the value of '${k}' exceeded the quota.`);
	s.size = size;
	s.m.set(k, v);
	s.changed && s.changed(k);
	storetold(s, k, old === undefined ? null : old, v);
}
function storedel(s, k) {
	const old = s.m.get(k);
	if (old === undefined)
		return;
	if (s.size !== undefined)
		s.size -= k.length + old.length;
	s.m.delete(k);
	s.changed && s.changed(k);
	storetold(s, k, old, null);
}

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
	const s = {m, use, changed, size: undefined};
	// (a key that names something of Storage's own is not seen as a property)
	const own = (t, k) => typeof k === 'string' && !(k in Storage.prototype) && (use(), m.has(k));
	const o = new Proxy(new Storage(KEY), {
		get(t, k, self) { return own(t, k) ? m.get(k) : Reflect.get(t, k, self); },
		set(t, k, v, self) {
			if (typeof k !== 'string')
				return self === o ? Reflect.set(t, k, v) : Reflect.defineProperty(self, k, {value: v, writable: true, enumerable: true, configurable: true});
			use();
			storeset(s, k, str(v));
			return true;
		},
		defineProperty(t, k, d) {
			if (typeof k !== 'string')
				return Reflect.defineProperty(t, k, d);
			if ('get' in d || 'set' in d)
				return false;
			use();
			storeset(s, k, str(d.value));
			return true;
		},
		deleteProperty(t, k) {
			if (!own(t, k))
				return Reflect.deleteProperty(t, k);
			storedel(s, k);
			return true;
		},
		has(t, k) { return own(t, k) || Reflect.has(t, k); },
		ownKeys(t) { use(); return [...m.keys()].filter((k) => !(k in Storage.prototype)).concat(Reflect.ownKeys(t)); },
		getOwnPropertyDescriptor(t, k) { return own(t, k) ? {value: m.get(k), writable: true, enumerable: true, configurable: true} : Reflect.getOwnPropertyDescriptor(t, k); },
		preventExtensions() { return false; },
	});
	STORES.set(o, s);
	s.self = o;
	return o;
}

// ---- encodings, base64, blobs ----

// the encodings there are tables for (lib/convcs), by their labels
// (Encoding 4.2), and those there are none for: only named
const ENCODINGS = new Map(), ENCODINGNAMES = new Map();
for (const l of ['utf-8 unicode-1-1-utf-8 unicode11utf8 unicode20utf8 utf8 x-unicode20utf8',
	'ibm866 866 cp866 csibm866',
	'iso-8859-2 csisolatin2 iso-ir-101 iso8859-2 iso88592 iso_8859-2 iso_8859-2:1987 l2 latin2',
	'iso-8859-3 csisolatin3 iso-ir-109 iso8859-3 iso88593 iso_8859-3 iso_8859-3:1988 l3 latin3',
	'iso-8859-4 csisolatin4 iso-ir-110 iso8859-4 iso88594 iso_8859-4 iso_8859-4:1988 l4 latin4',
	'iso-8859-5 csisolatincyrillic cyrillic iso-ir-144 iso8859-5 iso88595 iso_8859-5 iso_8859-5:1988',
	'iso-8859-6 arabic asmo-708 csiso88596e csiso88596i csisolatinarabic ecma-114 iso-8859-6-e iso-8859-6-i iso-ir-127 iso8859-6 iso88596 iso_8859-6 iso_8859-6:1987',
	'iso-8859-7 csisolatingreek ecma-118 elot_928 greek greek8 iso-ir-126 iso8859-7 iso88597 iso_8859-7 iso_8859-7:1987 sun_eu_greek',
	'iso-8859-8 csiso88598e csisolatinhebrew hebrew iso-8859-8-e iso-ir-138 iso8859-8 iso88598 iso_8859-8 iso_8859-8:1988 visual',
	'iso-8859-10 csisolatin6 iso-ir-157 iso8859-10 iso885910 l6 latin6',
	'iso-8859-15 csisolatin9 iso8859-15 iso885915 iso_8859-15 l9',
	'koi8-r cskoi8r koi koi8 koi8_r',
	'windows-874 dos-874 iso-8859-11 iso8859-11 iso885911 tis-620',
	'windows-1250 cp1250 x-cp1250',
	'windows-1251 cp1251 x-cp1251',
	'windows-1252 ansi_x3.4-1968 ascii cp1252 cp819 csisolatin1 ibm819 iso-8859-1 iso-ir-100 iso8859-1 iso88591 iso_8859-1 iso_8859-1:1987 l1 latin1 us-ascii x-cp1252',
	'gbk chinese csgb2312 csiso58gb231280 gb2312 gb_2312 gb_2312-80 iso-ir-58 x-gbk',
	'big5 big5-hkscs cn-big5 csbig5 x-x-big5',
	'shift_jis csshiftjis ms932 ms_kanji shift-jis sjis windows-31j x-sjis',
	'euc-jp cseucpkdfmtjapanese x-euc-jp',
	'utf-16le csunicode iso-10646-ucs-2 ucs-2 unicode unicodefeff utf-16',
	'utf-16be unicodefffe'])
	for (const n of l.split(' '))
		ENCODINGS.set(n, l.slice(0, (l + ' ').indexOf(' ')));
for (const [n, e] of ENCODINGS)
	ENCODINGNAMES.set(n, e);
for (const l of ['iso-8859-8-i csiso88598i logical',
	'iso-8859-13 iso8859-13 iso885913',
	'iso-8859-14 iso8859-14 iso885914',
	'iso-8859-16 ',
	'koi8-u koi8-ru',
	'macintosh csmacintosh mac x-mac-roman',
	'windows-1253 cp1253 x-cp1253',
	'windows-1254 cp1254 csisolatin5 iso-8859-9 iso-ir-148 iso8859-9 iso88599 iso_8859-9 iso_8859-9:1989 l5 latin5 x-cp1254',
	'windows-1255 cp1255 x-cp1255',
	'windows-1256 cp1256 x-cp1256',
	'windows-1257 cp1257 x-cp1257',
	'windows-1258 cp1258 x-cp1258',
	'x-mac-cyrillic x-mac-ukrainian',
	'gb18030 ',
	'iso-2022-jp csiso2022jp',
	'euc-kr cseuckr csksc56011987 iso-ir-149 korean ks_c_5601-1987 ks_c_5601-1989 ksc5601 ksc_5601 windows-949',
	'x-user-defined '])
	for (const n of l.split(' '))
		ENCODINGNAMES.set(n, l.slice(0, (l + ' ').indexOf(' ')));
// (what is not to be read at all: Encoding 14.1)
for (const n of 'csiso2022kr hz-gb-2312 iso-2022-cn iso-2022-cn-ext iso-2022-kr replacement'.split(' '))
	(ENCODINGS.set(n, 'replacement'), ENCODINGNAMES.set(n, 'replacement'));
const csname = (cs) => {
	if (!cs)
		return 'UTF-8';
	cs = cs === 'cp932' ? 'shift_jis' : ENCODINGNAMES.get(lowascii(cs)) || cs;
	return /^(windows|x-|macintosh|gb18030|replacement)/.test(cs) ? cs : cs === 'big5' ? 'Big5' : cs === 'shift_jis' ? 'Shift_JIS' : cs.toUpperCase();
};
// bytes (one a character) as text, and the encoding they turned out to be
// in: said to be cs, or by what they are if that is HTML (1) or XML (2)
const bytesin = (s, cs, kind = 0) => N.canvas('decode', [kind], cs + '\n' + s);
// and text as bytes in cs, a character each: what it has not, as &#n;
const bytesout = (s, cs) => (s = s.toWellFormed(), !/[^\0-\x7f]/.test(s) ? s : /^utf-/i.test(cs) ? bytestr(utf8(s)) : N.canvas('encode', [], cs + '\n' + s)[0]);

// urlpattern.js

// streams.js
// fetch.js
// events.js
// observable.js
// scheduler.js

// a form's entries (HTML §4.10.21.4), with its submitter
function formentries(form, submitter, at, cs) {
	const r = [];
	for (const c of formcontrols(form, 'input,select,textarea,button')) {
		const name = N.attr(c, 'name');
		if (isdisabled(c))
			continue;
		if (FACE(c)) {
			r.push(...faceentries(c, name));
			continue;
		}
		const w = wrap(c);
		const tag = N.name(c);
		if (c === submitter && tag === 'input' && w.type === 'image') {
			const [x, y] = (at || '0,0').split(','), pre = name ? name + '.' : '';
			r.push([pre + 'x', x], [pre + 'y', y]);
			continue;
		}
		if (name === null || name === '' || w.closest('datalist'))
			continue;
		if (tag === 'input') {
			const t = w.type;
			if ((t === 'checkbox' || t === 'radio') && !w.checked)
				continue;
			if ((t === 'submit' || t === 'image' || t === 'button' || t === 'reset') && c !== submitter)
				continue;
			if (t === 'file') {
				const l = [...w.files];
				for (const f of l.length ? l : [new File([], '', {type: 'application/octet-stream'})])
					r.push([name, f]);
				continue;
			}
			r.push([name, t === 'hidden' && lowascii(name) === '_charset_' && !w.hasAttribute('value') ? cs : t === 'checkbox' || t === 'radio' ? w.getAttribute('value') ?? 'on' : w.value]);
		} else if (tag === 'button') {
			if (c === submitter)
				r.push([name, w.value]);
		} else if (tag === 'select') {
			for (const o of optsin(c))
				if (N.attr(o, 'selected') !== null)
					r.push([name, wrap(o).value]);
			if (shownoption(c))
				r.push([name, wrap(shownoption(c)).value]);
		} else
			r.push([name, tag === 'textarea' && lowascii(N.attr(c, 'wrap') || '') === 'hard' ? hardwrapped(w.value, w.cols) : w.value]);
		const dir = tag === 'textarea' || tag === 'input' && ['hidden', 'text', 'search', 'tel', 'url', 'email', 'password', 'submit'].includes(w.type) ? N.attr(c, 'dirname') : null;
		if (dir)
			r.push([dir, w.matches(':dir(rtl)') ? 'rtl' : 'ltr']);
	}
	return r;
}

// a textarea's text with the lines it wraps in, cols characters at most,
// made lines of their own (HTML 4.10.11's textarea wrapping transformation)
function hardwrapped(v, cols) {
	return v.split('\n').map((l) => {
		const r = [];
		while (l.length > cols) {
			let k = l.lastIndexOf(' ', cols) + 1;
			if (k === 0)
				k = cols - (/[\ud800-\udbff]/.test(l[cols - 1]) && cols > 1 ? 1 : 0);
			r.push(l.slice(0, k));
			l = l.slice(k);
		}
		return [...r, l].join('\n');
	}).join('\n');
}
const enctypeof = (v) => { v = lowascii(v || ''); return v === 'multipart/form-data' || v === 'text/plain' ? v : 'application/x-www-form-urlencoded'; };
const urlenc = (s) => s.replace(/[^A-Za-z0-9*._-]/g, (c) => c === ' ' ? '+' : '%' + (256 + c.charCodeAt(0)).toString(16).slice(1).toUpperCase());
function formcharset(form) {	// (HTML 4.10.21.5: the first it accepts, or its document's)
	const said = N.attr(form, 'accept-charset');
	for (const l of said === null ? [] : said.trim().split(/[\t\n\f\r ]+/)) {
		const e = ENCODINGS.get(lowascii(l));
		if (e !== undefined)
			return e.startsWith('utf-') || e === 'replacement' ? 'utf-8' : e;
	}
	const d = lowascii(said ? 'utf-8' : docof(form).characterSet);
	return d.startsWith('utf-') ? 'utf-8' : d;
}
const submitby = (form, b) => lowascii((b && N.attr(b, 'formmethod')) || N.attr(form, 'method') || 'get');
function submitform(form, submitter, at) {	// (at: where an image was clicked; undefined, a script's submit())
	if (FORMING.has(form))
		return;
	const f = wrap(form);
	const action = (submitter && N.attr(submitter, 'formaction') !== null ? N.attr(submitter, 'formaction') : N.attr(form, 'action')) || docof(form).URL;
	const method = submitby(form, submitter);
	if (method === 'dialog') {	// (HTML §4.10.22.3)
		const d = f.closest('dialog');
		if (d && d.open)
			closedialog(d, at ? at : submitter ? N.attr(submitter, 'value') : null, submitter ? wrap(submitter) : null);
		return;
	}
	const u = docof(form) === document ? docparse(action, f.baseURI) : parseurl(action, f.baseURI);
	if (!u)
		return;
	if (CSPS.length && cspblocks(['form-action'], serialize(u)))
		return;
	const fd = framedoc(form), boxed = fd ? N.attr(FRAMEDOCS.get(fd).el, 'sandbox') : null;
	if (boxed !== null && !sandboxhas(boxed, 'allow-forms')) {
		console.error("form not sent: the frame's sandbox lets it send none");
		return;
	}
	const cs = formcharset(form);
	const l = formdatalist(form, submitter, at, csname(cs));
	if (!indocument(form))	// (a formdata listener took it out)
		return;
	let type = 'application/x-www-form-urlencoded', body = '';
	if (method === 'post')
		type = enctypeof((submitter ? N.attr(submitter, 'formenctype') : null) ?? N.attr(form, 'enctype'));
	if (type === 'multipart/form-data') {
		const [b, at] = multipart(l, cs);
		(body = b, type += '; boundary=' + at);
	} else {
		const p = l.map(([k, v]) => [crlf(k), crlf(typeof v === 'string' ? v : v._name)]);
		body = type === 'text/plain' ? bytesout(p.map(([k, v]) => k + '=' + v + '\r\n').join(''), cs) :
			p.map(([k, v]) => urlenc(bytesout(k, cs)) + '=' + urlenc(bytesout(v, cs))).join('&');
	}
	// its target a frame of the page's: shown there, and not in the page's
	// place (what it is called now, not when it is gone to)
	const to = submitter && N.attr(submitter, 'formtarget') !== null ? opensin(submitter, 'formtarget') : opensin(form, 'target');
	if (at !== undefined)	// (what a click does is in the place of what its listeners' submit() would)
		for (const [k, f] of FORMPLAN)
			f.form === form && FORMPLAN.delete(k);
	planned(to ?? form, form, () => formgoes(to, method, u, type, body));
}

// One navigation by a form of a place at a time, after the script that
// asked for it: a later one in its stead (HTML 4.10.21.3's planned
// navigation), or another of that frame's (framesend)
const FORMPLAN = new Map();
function planned(to, form, f) {
	f.form = form;
	FORMPLAN.set(to, f);
	queuetask(() => {
		if (FORMPLAN.get(to) !== f)
			return;
		FORMPLAN.delete(to);
		f();
	});
}

function formgoes(to, method, u, type, body) {
	if (to !== null && to !== G) {
		if (method === 'get') {
			u.query = body;
			framesend(to, serialize(u));
		} else if (method === 'post')
			framesend(to, serialize(u), type, body);
		return;
	}
	if (method === 'get') {
		u.query = body;
		navigate(serialize(u), false);
	} else if (method === 'post') {
		// a sign-in's password, an OAuth form_post: posted as a person's
		// submit is
		N.navigate(serialize(u), false, 'POST', type, body);
	}
}

// observers.js

// perf.js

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

const console = Object.assign(Object.create({}), {
	log: logger(''), info: logger(''), debug: logger(''), warn: logger('warning'), error: logger('error'),
	trace: logger('trace'), dir: (v) => N.log(indent + inspect(v)), dirxml: logger(''),
	table: (v) => N.log(indent + inspect(v)),
	group(...a) { if (a.length) N.log(indent + format(a)); indent += '  '; },
	groupCollapsed(...a) { console.group(...a); },
	groupEnd() { indent = indent.slice(2); },
	time(l = 'default') { timers.set(l, N.now()); },
	timeEnd(l = 'default') { const t = timers.get(l); if (t !== undefined) { N.log(indent + l + ': ' + (N.now() - t) + ' ms'); timers.delete(l); } },
	timeLog(l = 'default') { const t = timers.get(l); if (t !== undefined) N.log(indent + l + ': ' + (N.now() - t) + ' ms'); },
	count(l = 'default') { const n = (counts.get(l) || 0) + 1; counts.set(l, n); N.log(indent + l + ': ' + n); },
	countReset(l = 'default') { counts.delete(l); },
	assert(c, ...a) { if (!c) N.log(indent + 'Assertion failed' + (a.length ? ': ' + format(a) : '')); },
	clear() {},
	profile() {}, profileEnd() {}, timeStamp() {},
});
for (const k of ['time', 'timeEnd', 'timeLog', 'count', 'countReset']) {	// (their label made a string)
	const f = console[k];
	console[k] = {[k](label = 'default', ...a) { Reflect.apply(f, console, [str(label), ...a]); }}[k];
	defineProperty(console[k], 'length', {value: 0, configurable: true});
}
for (const k of ['assert', 'table', 'dir', 'group', 'groupCollapsed'])
	defineProperty(console[k], 'length', {value: 0, configurable: true});
defineProperty(console, Symbol.toStringTag, {value: 'console', configurable: true});

// what script threw and nothing caught: the window's error event, then the console
let reporting = false;

// where it was thrown, or now is: [file, line, column] of a page's own script
function thrownat(x) {
	const d = x instanceof Error ? Object.getOwnPropertyDescriptor(x, 'stack') : undefined;
	for (const st of [d && d.value, new Error().stack])
		if (typeof st === 'string')
			for (const m of st.matchAll(/\n\s+at (?:.*\()?([a-z][-+.a-z0-9]*:[^\s()]*?):(\d+):(\d+)\)?(?=\n|$)/g))
				return [m[1], +m[2], +m[3]];
	return [pageurl, 0, 0];
}
function report(x, to = G, muted = false) {	// (to: the window it is told to; muted: of a script of another origin's, which says nothing of itself: HTML 8.1.4.6)
	if (reporting) {
		N.log('error: ' + inspect(x));
		return;
	}
	reporting = true;
	try {
		const message = 'Uncaught ' + (x instanceof Error ? x.name + ': ' + x.message : inspect(x, 1)), [filename, lineno, colno] = thrownat(x);
		const ev = trusted(new ErrorEvent('error', muted ? {cancelable: true, message: 'Script error.', error: null} : {cancelable: true, message, error: x, filename, lineno, colno}));
		const said = !dispatch(to, ev);
		if (INWORKER && !said)
			N.worker('post', 0, 'e' + JSON.stringify({message, filename, lineno, colno}));
		if (!said)
			N.log('Uncaught ' + (x instanceof Error ? (x.stack && x.stack.indexOf(x.message) >= 0 ? x.stack : x.name + ': ' + x.message) : inspect(x, 1)));
	} catch (y) {
		N.log('error: ' + inspect(x));
	} finally {
		reporting = false;
	}
}

// xpath.js

// ---- the rest of the window ----

class Crypto {
	constructor(k) { if (k !== KEY) throw new TypeError('Illegal constructor'); }
	getRandomValues(a) {
		opneeds('getRandomValues', 'Crypto', 1, arguments.length);
		if (!ArrayBuffer.isView(a) || a instanceof Float32Array || a instanceof Float64Array || a instanceof DataView)
			throw domerr('TypeMismatchError', "Failed to execute 'getRandomValues' on 'Crypto': The provided ArrayBufferView is of type '" + (a && a.constructor && a.constructor.name) + "', which is not an integer array type.");
		if (a.byteLength > 65536)
			throw new QuotaExceededError("Failed to execute 'getRandomValues' on 'Crypto': The ArrayBufferView's byte length (" + a.byteLength + ') exceeds the number of bytes of entropy available via this API (65536).');
		const b = N.random(a.byteLength);
		new Uint8Array(a.buffer, a.byteOffset, a.byteLength).set(b);
		return a;
	}
	randomUUID() {
		const b = N.random(16);
		b[6] = b[6] & 0x0f | 0x40;
		b[8] = b[8] & 0x3f | 0x80;
		const h = b.map((x) => (x < 16 ? '0' : '') + x.toString(16)).join('');
		return h.slice(0, 8) + '-' + h.slice(8, 12) + '-' + h.slice(12, 16) + '-' + h.slice(16, 20) + '-' + h.slice(20);
	}
	get subtle() { return SUBTLECRYPTO; }
}
const crypto = new Crypto(KEY);
globals({Crypto});

const UA = 'Mozilla/5.0 (InferNode; Inferno) Charon/1.0';

// (there are none)
class PluginArray {
	constructor(key) { if (key !== KEY) throw illegal(); }
	refresh() {}
	get length() { return 0; }
	item(n) { opneeds('item', 'PluginArray', 1, arguments.length); return null; }
	namedItem(s) { opneeds('namedItem', 'PluginArray', 1, arguments.length); return null; }
}
class MimeTypeArray {
	constructor(key) { if (key !== KEY) throw illegal(); }
	get length() { return 0; }
	item(n) { opneeds('item', 'MimeTypeArray', 1, arguments.length); return null; }
	namedItem(s) { opneeds('namedItem', 'MimeTypeArray', 1, arguments.length); return null; }
}
iterated(PluginArray, MimeTypeArray, HTMLFormElement, HTMLSelectElement, HTMLAllCollection);
class Plugin {
	constructor(key) { throw illegal(); }
	get name() { return ''; }
	get description() { return ''; }
	get filename() { return ''; }
	get length() { return 0; }
	item(n) { opneeds('item', 'Plugin', 1, arguments.length); return null; }
	namedItem(s) { opneeds('namedItem', 'Plugin', 1, arguments.length); return null; }
}
class MimeType {
	constructor(key) { throw illegal(); }
	get type() { return ''; }
	get description() { return ''; }
	get suffixes() { return ''; }
	get enabledPlugin() { return null; }
}
for (const C of [PluginArray, MimeTypeArray, Plugin, MimeType]) {
	strict(C);
	strictops(C, {item: 1, namedItem: 1});
}
globals({PluginArray, MimeTypeArray, Plugin, MimeType});

class Clipboard extends EventTarget {	// (the machine's is not a page's to read or write)
	constructor(key) { if (key !== KEY) throw illegal(); super(); }
	read(formats = {}) { return Promise.reject(domerr('NotAllowedError', "Failed to execute 'read' on 'Clipboard': Read permission denied.")); }
	readText() { return Promise.reject(domerr('NotAllowedError', "Failed to execute 'readText' on 'Clipboard': Read permission denied.")); }
	write(data) { return Promise.reject(domerr('NotAllowedError', "Failed to execute 'write' on 'Clipboard': Write permission denied.")); }
	writeText(data) { return Promise.reject(domerr('NotAllowedError', "Failed to execute 'writeText' on 'Clipboard': Write permission denied.")); }
}
class ClipboardItem {
	#m = new Map();
	#style;
	constructor(items, options = {}) {
		if (!isobj(items))
			throw new TypeError("Failed to construct 'ClipboardItem': The provided value is not of type 'record<DOMString, ClipboardItemData>'.");
		for (const k of Object.keys(items)) {
			if (k.startsWith('web ') ? !mimetyped(k.slice(4)) : !mimetyped(k))
				throw new TypeError(`Failed to construct 'ClipboardItem': '${k}' is not a valid MIME type.`);
			this.#m.set(k, items[k]);
		}
		if (!this.#m.size)
			throw new TypeError("Failed to construct 'ClipboardItem': Empty dictionary argument");
		const s = options && options.presentationStyle;
		this.#style = s === undefined || s === null ? 'unspecified' : str(s);
		if (!['unspecified', 'inline', 'attachment'].includes(this.#style))
			throw new TypeError(`Failed to construct 'ClipboardItem': The provided value '${this.#style}' is not a valid enum value of type PresentationStyle.`);
		hidden(this, {_types: Object.freeze([...this.#m.keys()])});
	}
	get presentationStyle() { return this.#style; }
	get types() { return this.#m, this._types; }
	async getType(type) {
		const m = this.#m, k = str(type);
		if (!m.has(k))
			throw domerr('NotFoundError', "Failed to execute 'getType' on 'ClipboardItem': The type was not found");
		const v = await m.get(k);
		return v instanceof Blob ? v : new Blob([str(v)], {type: k});
	}
	static supports(type) {
		opneeds('supports', 'ClipboardItem', 1, arguments.length);
		const t = str(type);
		return ['text/plain', 'text/html', 'image/png', 'image/svg+xml'].includes(t) || t.startsWith('web ') && !!mimetyped(t.slice(4));
	}
}
const mimetyped = (s) => /^[!#$%&'*+\-.^_`|~\w]+\/[!#$%&'*+\-.^_`|~\w]+(?:\s*;.*)?$/.test(s);
class StorageManager {
	constructor(key) { if (key !== KEY) throw illegal(); }
	persisted() { return Promise.resolve(false); }
	persist() { return Promise.resolve(false); }
	estimate() { return Promise.resolve({quota: 0, usage: 0}); }
}
const PERMISSIONNAMES = new Set(('geolocation notifications push midi camera microphone background-fetch background-sync persistent-storage ambient-light-sensor accelerometer gyroscope magnetometer ' +
	'screen-wake-lock nfc display-capture clipboard-read clipboard-write payment-handler idle-detection periodic-background-sync storage-access window-management local-fonts top-level-storage-access keyboard-lock pointer-lock speaker-selection').split(' '));
class Permissions {	// (nothing of these is given)
	constructor(key) { if (key !== KEY) throw illegal(); }
	async query(permissionDesc) {
		opneeds('query', 'Permissions', 1, arguments.length);
		if (!isobj(permissionDesc))
			throw new TypeError("Failed to execute 'query' on 'Permissions': parameter 1 is not of type 'object'.");
		const n = permissionDesc.name;
		if (n === undefined)
			throw new TypeError("Failed to execute 'query' on 'Permissions': Failed to read the 'name' property from 'PermissionDescriptor': Required member is undefined.");
		if (!PERMISSIONNAMES.has(str(n)))
			throw new TypeError(`Failed to execute 'query' on 'Permissions': Failed to read the 'name' property from 'PermissionDescriptor': The provided value '${str(n)}' is not a valid enum value of type PermissionName.`);
		return new PermissionStatus(KEY, str(n));
	}
}
class PermissionStatus extends EventTarget {
	#name;
	constructor(key, name) { if (key !== KEY) throw illegal(); super(); this.#name = name; }
	get state() { return this.#name, 'denied'; }
	get name() { return this.#name; }
}
class ScreenOrientation extends EventTarget {
	constructor(key) { if (key !== KEY) throw illegal(); super(); }
	lock(orientation) {
		if (!['any', 'natural', 'landscape', 'portrait', 'portrait-primary', 'portrait-secondary', 'landscape-primary', 'landscape-secondary'].includes(str(orientation)))
			return Promise.reject(new TypeError(`Failed to execute 'lock' on 'ScreenOrientation': The provided value '${str(orientation)}' is not a valid enum value of type OrientationLockType.`));
		return Promise.reject(domerr('NotSupportedError', "Failed to execute 'lock' on 'ScreenOrientation': screen.orientation.lock() is not available on this device."));
	}
	unlock() {}
	get type() { return 'landscape-primary'; }
	get angle() { return 0; }
}
handlerprops(PermissionStatus.prototype, ['change']);
handlerprops(ScreenOrientation.prototype, ['change']);
for (const [C, lens, later] of [[Clipboard, {write: 1, writeText: 1}, 'read readText write writeText'], [ClipboardItem, {getType: 1}, 'getType'], [StorageManager, {}, 'persisted persist estimate'],
	[Permissions, {query: 1}, 'query'], [PermissionStatus, {}, ''], [ScreenOrientation, {lock: 1}, 'lock']]) {
	strict(C, C === ClipboardItem ? 1 : 0);
	strictops(C, lens, later);
}
globals({Clipboard, ClipboardItem, StorageManager, Permissions, PermissionStatus, ScreenOrientation});

const NAVIGATOR = {
	userAgent: UA, appVersion: UA.slice(8), appName: 'Netscape', appCodeName: 'Mozilla', product: 'Gecko',
	productSub: '20100101', taintEnabled: () => false, oscpu: 'Inferno', vendor: '', vendorSub: '', platform: 'Inferno', language: 'en-US', languages: Object.freeze(['en-US', 'en']),
	onLine: true, cookieEnabled: true, doNotTrack: '1', hardwareConcurrency: 1, maxTouchPoints: 0, deviceMemory: 1,
	webdriver: false, pdfViewerEnabled: false, globalPrivacyControl: true,
	plugins: new PluginArray(KEY), mimeTypes: new MimeTypeArray(KEY),
	connection: {effectiveType: '4g', downlink: 10, rtt: 50, saveData: false, type: 'unknown', addEventListener() {}, removeEventListener() {}},
	sendBeacon,
	javaEnabled: () => false,
	vibrate: () => false,
	share: () => Promise.reject(domerr('NotAllowedError', 'sharing is not supported')),
	canShare: () => false,
	registerProtocolHandler(scheme, url) {
		opneeds('registerProtocolHandler', 'Navigator', 2, arguments.length);
		handlerurl('registerProtocolHandler', scheme, url);
	},
	getGamepads: () => [],
	userActivation: new UserActivation(KEY),
	clipboard: new Clipboard(KEY), permissions: new Permissions(KEY), storage: new StorageManager(KEY),
	scheduling: {isInputPending: () => false},
	unregisterProtocolHandler(scheme, url) {
		opneeds('unregisterProtocolHandler', 'Navigator', 2, arguments.length);
		handlerurl('unregisterProtocolHandler', scheme, url);
	},
};
// (what a page asks to handle is looked at, and not given to it)
const HANDLED = new Set('bitcoin ftp ftps geo im irc ircs magnet mailto matrix mms news nntp openpgp4fpr sftp sip sms smsto ssh tel urn webcal wtai xmpp'.split(' '));
function handlerurl(op, scheme, url) {
	const what = `Failed to execute '${op}' on 'Navigator': `;
	scheme = lowascii(str(scheme));
	url = str(url).toWellFormed();
	if (!HANDLED.has(scheme) && !/^web\+[a-z]+$/.test(scheme))
		throw domerr('SecurityError', what + `The scheme '${scheme}' doesn't belong to the scheme allowlist.`);
	const u = url.includes('%s') ? parseurl(url, baseurl()) : null;
	if (!u)
		throw domerr('SyntaxError', what + `The url provided ('${url}') is not valid.`);
	if (!/^https?:$/.test(u.protocol) || origin(u) !== pageorigin())
		throw domerr('SecurityError', what + 'Can only register custom handler in the document\'s origin.');
}
class External {
	constructor(key) { if (key !== KEY) throw illegal(); }
	AddSearchProvider() {}
	IsSearchProviderInstalled() {}
}
globals({External});
class Navigator { constructor(key) { if (key !== KEY) throw illegal(); } }
for (const k in NAVIGATOR)
	defineProperty(Navigator.prototype, k, typeof NAVIGATOR[k] === 'function' ? {value: NAVIGATOR[k], writable: true, enumerable: true, configurable: true} : getter(k, () => NAVIGATOR[k]));
strict(Navigator);
strictops(Navigator);
const navigator = new Navigator(KEY);
globals({Navigator});

class Screen {
	constructor(key) { if (key !== KEY) throw new TypeError('Illegal constructor'); }
	// (as large as the page's window, as CSS's device-width has it: what else there is is not a page's to know)
	get width() { return N.viewport()[0]; }
	get height() { return N.viewport()[1]; }
	get availWidth() { return this.width; }
	get availHeight() { return this.height; }
	get availLeft() { return 0; }
	get availTop() { return 0; }
	get colorDepth() { return 24; }
	get pixelDepth() { return 24; }
	get orientation() { return ORIENTATION; }
	get isExtended() { return false; }
}
const ORIENTATION = new ScreenOrientation(KEY);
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
		hidden(this, {_q: q, _n: ++mqls});
	}
	get media() { return mediatext(this._q); }
	get matches() {
		const at = this._at ? this._at() : 0, r = at ? FRAMEDOCS.get(at) : null;
		if (r)
			wrap(r.el).clientWidth;	// (its width is what the page's layout gives it)
		return N.media(this._q, at);
	}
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
let mqls = 0, mqlgen = -1;
function mediaheard(m) {
	if (MQLS.has(m))
		return;
	hidden(m, {_was: m.matches});
	for (const r of FRAMEDOCS.values())
		framesized(r);
	MQLS.add(m);
}

// a frame's size kept, for whether it is another later
function framesized(r) {
	sizesheard = true;
	if (r && r.doc && r.sized === undefined)
		r.sized = N.viewport(idof(r.doc)).slice(0, 2).join(' ');
}
// the windows' sizes and the media queries looked at again, and what
// changed told (HTML 8.1.7.3, CSSOM View 4.2)
function mediareport() {
	mqlgen = N.gen();
	for (const [i, r] of [...FRAMEDOCS]) {
		if (r.gone || !r.doc)
			continue;
		wrap(r.el).clientWidth;
		const [w, h] = N.viewport(i), was = r.sized;
		r.sized = w + ' ' + h;
		if (was !== undefined && was !== r.sized)
			imgsized(i);
		if (was !== undefined && was !== r.sized && r.heard)
			try { r.heard.dispatchEvent(trusted(new UIEvent('resize', {view: r.win || null}))); } catch (x) { report(x); }
	}
	if (MQLS.size === 0)
		return;
	const l = [];
	for (const m of [...MQLS].sort((a, b) => a._n - b._n)) {
		const is = m.matches;
		if (is !== m._was) {
			hidden(m, {_was: is});
			l.push([m, is]);
		}
	}
	for (const [m, matches] of l)
		try { fire(m, 'change', {media: m.media, matches}, MediaQueryListEvent); } catch (x) { report(x); }
}
const FormDataEvent = evclass('FormDataEvent', Event, {formData: null}, (init) => {
	if (!(init.formData instanceof FormData))
		throw new TypeError("Failed to construct 'FormDataEvent': Failed to read the 'formData' property from 'FormDataEventInit': " + (init.formData === undefined ? 'Required member is undefined.' : "Failed to convert value to 'FormData'."));
});
const MediaQueryListEvent = evclass('MediaQueryListEvent', Event, {media: '', matches: false});

function matchMedia(q) {
	if (this !== undefined && this !== null && this !== G)
		throw new TypeError('Illegal invocation');
	if (!arguments.length)
		throw new TypeError("Failed to execute 'matchMedia' on 'Window': 1 argument required, but only 0 present.");
	return new MediaQueryList(KEY, str(q));
}

// worker.js
// (among this page's own scripts and its workers': other pages are not told)
const CHANNELS = new Set();
let leaving = false;	// (this realm is a worker that has closed itself)
function broadcast(name, data, by) {
	if (leaving)
		return;
	for (const c of CHANNELS)
		if (c !== by && c._name === name) {
			const v = cloned(data, []);
			queuetask(() => { if (CHANNELS.has(c) && !leaving) fire(c, 'message', {data: v, origin: pageorigin()}, MessageEvent); });
		}
}
class BroadcastChannel extends EventTarget {
	constructor(name) {
		ctorneeds('BroadcastChannel', 1, arguments.length);
		super();
		hidden(this, {_name: str(name)});
		CHANNELS.add(this);
	}
	get name() { return this._name; }
	postMessage(message) {
		opneeds('postMessage', 'BroadcastChannel', 1, arguments.length);
		if (hasframed && asleep(this))	// (of a window that has gone: HTML 9.5)
			return;
		if (!CHANNELS.has(this))
			throw domerr('InvalidStateError', "Failed to execute 'postMessage' on 'BroadcastChannel': Channel is closed");
		const data = cloned(message, []);
		broadcast(this._name, data, this);
		broadcastout(this._name, data);
	}
	close() { CHANNELS.delete(this); }
}
handlerprops(BroadcastChannel.prototype, ['message', 'messageerror']);

// clone.js
// idb.js
// subtle.js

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
	return s.replace(/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|url\(\s*(?!["'\s])[^)]*\)/g, '');
}

const SUPPORTS = new Map();	// what CSS.supports was asked, answered
const CSS = {
	highlights: HIGHLIGHTS,
	supports(prop, value = undefined) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'supports' on 'CSS': 1 argument required, but only 0 present.");
		let c = str(prop);
		if (value !== undefined || arguments.length > 1) {	// a declaration: nothing of it may end it or begin another
			value = closedvalue(str(value));
			if (value === null || !/^(?:--.+|-?[a-z][-a-z0-9]*)$/i.test(c) || !evenparens(unquoted(value)) || /[!;]/.test(unquoted(value).replace(/\\./g, '')) || !/\S/.test(value))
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
		if (arguments.length === 0)
			throw typeerr("Failed to execute 'escape' on 'CSS': 1 argument required, but only 0 present.");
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
defineProperty(CSS, Symbol.toStringTag, {value: 'CSS', configurable: true});

// typedom.js
// animate.js

// csp.js
// trusted.js

// an element of HTML's, whatever kind of document this is (in an SVG
// file createElement's are of no namespace, and are not images or canvases)
function htmlel(name) { return document.createElementNS(HTMLNS, name); }
function Image() {
	if (new.target === undefined)
		throw new TypeError("Failed to construct 'Image': Please use the 'new' operator, this DOM object constructor cannot be called as a function.");
	const [width, height] = arguments, img = htmlel('img');
	if (width !== undefined)
		img.setAttribute('width', str(width));
	if (height !== undefined)
		img.setAttribute('height', str(height));
	return img;
}
defineProperty(Image, 'prototype', {value: HTMLImageElement.prototype, writable: false});

function Option(text = '', value, defaultSelected = false, selected = false) {
	if (new.target === undefined)
		throw new TypeError("Failed to construct 'Option': Please use the 'new' operator, this DOM object constructor cannot be called as a function.");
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
defineProperty(Option, 'prototype', {value: HTMLOptionElement.prototype, writable: false});

function Audio() {
	const src = arguments[0];
	if (new.target === undefined)
		throw new TypeError("Failed to construct 'Audio': Please use the 'new' operator, this DOM object constructor cannot be called as a function.");
	const a = htmlel('audio');
	a.setAttribute('preload', 'auto');
	if (src !== undefined)
		a.setAttribute('src', str(src));
	return a;
}
defineProperty(Audio, 'prototype', {value: G.HTMLAudioElement.prototype, writable: false});

class DOMParser {
	parseFromString(s, type) {
		opneeds('parseFromString', 'DOMParser', 2, arguments.length);
		s = ttvet('HTML', s, 'DOMParser parseFromString');
		type = str(type);
		if (![HTMLTYPE, 'text/xml', XMLTYPE, XHTMLTYPE, 'image/svg+xml'].includes(type))
			throw new TypeError("Failed to execute 'parseFromString' on 'DOMParser': The provided value '" + type + "' is not a valid enum value of type SupportedType.");
		const [i, quirks] = type === HTMLTYPE ? N.parsedoc(s, false) : parsexmldoc(s);
		started(N.children(i, true));
		const d = newdoc(type === HTMLTYPE ? HTMLDocument : XMLDocument, type, i);
		hidden(d, {_url: (this._doc || document).URL, _quirks: quirks});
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
strictops(XMLSerializer);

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
	const d = framedoc(i);
	return (d ? W[d]._quirks : N.quirks) ? N.name(i) === 'body' && N.parent(i) === rootel(d) : i === rootel(d);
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
// what scrolls d's window, which is in quirks mode: its body, if that is
// not a scroller itself (CSSOM View 4)
function quirkscroller(d) {
	const b = d.body, flows = (i) => [N.computed(i, 'overflow-x'), N.computed(i, 'overflow-y')];
	if (!b || N.name(idof(b)) !== 'body')
		return null;
	const i = idof(b), p = N.parent(i);
	if (N.box(i)[0] && flows(p).some((v) => v !== 'visible') && flows(i).some((v) => v !== 'visible' && v !== 'clip'))
		return null;
	return b;
}
// where i is in the page, as seenbox has it: what is drawn in an svg too
function pageplace(i) {
	const b = seenbox(i);
	if (b[0] || N.ns(i) !== 1 || N.name(i) === 'svg')
		return b;
	const r = wrap(i).getBoundingClientRect(), [, , sx, sy] = scrolledview(framedoc(i));
	return [r.width || r.height ? 1 : 0, r.x + sx, r.y + sy, r.width, r.height];
}
// whether i is where what is absolutely positioned in it is placed by
const holdsabs = (i) => N.computed(i, 'position') !== 'static' || ['transform', 'translate', 'rotate', 'scale', 'perspective', 'filter'].some((p) => N.computed(i, p) !== 'none') ||
	/layout|paint|strict|content/.test(N.computed(i, 'contain')) || N.computed(i, 'content-visibility') !== 'visible';
// (part: of what is in the frame i, where it is from i's corner, and how large)
function scrollinto(i, o, needed, part) {
	let block = 'start', inline = 'nearest';
	const one = o !== null && typeof o === 'object' && o.container !== undefined && str(o.container);
	if (one !== false && one !== 'all' && one !== 'nearest')
		throw new TypeError(`Failed to execute 'scrollIntoView' on 'Element': Failed to read the 'container' property from 'ScrollIntoViewOptions': The provided value '${one}' is not a valid enum value of type ScrollIntoViewContainer.`);
	if (o !== null && typeof o === 'object') {
		block = o.block === undefined ? 'start' : str(o.block);
		inline = o.inline === undefined ? 'nearest' : str(o.inline);
	} else if (o === false)
		block = 'end';
	const how = scrollhow(o), all = [];
	const done = () => all.length === 1 ? all[0] : Promise.all(all).then((l) => ({interrupted: l.some((r) => r.interrupted)}));
	if (!pageplace(i)[0] || cvskips(i) & 1)
		return done();
	cvshow(i);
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
		let [, bx, byy, bw, bh] = pageplace(i);
		if (part)
			[bx, byy, bw, bh] = [bx + part[0], byy + part[1], part[2], part[3]];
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
	const up = flatup;
	let away = N.computed(i, 'position') === 'absolute';	// (what is up to its containing block does not scroll it)
	for (let p = up(i); p > 1 && !isviewportel(p); p = up(p)) {
		if (N.kind(p) !== ELEMENT)
			continue;
		if (away) {
			if (!holdsabs(p))
				continue;
			away = false;
		}
		if (N.computed(p, 'position') === 'absolute')
			away = true;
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
				if (one === 'nearest')
					return done();
			}
		}
	}
	// a fixed box moves with the page on the axes its anchor places it by
	const axes = fixed ? +N.computed(holder, '\u0000follows') : 3;
	if (!axes)
		return done();
	const fd = framedoc(i), [vw, vh, sx, sy] = scrolledview(fd);
	const [dx, dy] = by(rootel(fd), sx, sy, vw, vh);
	if (axes & 1 && dx !== 0 || axes & 2 && dy !== 0)
		all.push(scrollgo(fd, axes & 1 ? sx + dx : sx, axes & 2 ? sy + dy : sy, how));
	const r = fd && FRAMEDOCS.get(fd);
	if (r && !r.gone && one !== 'nearest') {	// (and the frame, in the page it is in)
		const [, , nx, ny] = N.viewport(fd), b = pageplace(i), q = part || [0, 0, b[3], b[4]], e = (s) => parseFloat(N.computed(r.el, 'border-' + s + '-width')) + parseFloat(N.computed(r.el, 'padding-' + s)) || 0;
		if (b[0])
			all.push(scrollinto(r.el, o, needed, [b[1] + q[0] - nx + e('left'), b[2] + q[1] - ny + e('top'), q[2], q[3]]));
	}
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
function scrollgo(i, x, y, how = 'auto', into, by = 0) {	// i: 0 is the window, a frame's document its; by: 1, said how far to go, not where
	by |= pagekey;
	const win = i === 0 || FRAMEDOCS.has(i), el = win ? rootel(i) : i, snaps = el && N.computed(el, 'scroll-snap-type') !== 'none', snapway = (n) => { if (snaps) N.computed(el, '\0snapway ' + n); };
	const at = () => win ? N.viewport(i).slice(2, 4) : N.elscroll(i, 0, 0, false) || [0, 0];
	const set = (x, y) => { win ? i ? (N.scroll(x, y, i), scheduleobserve()) : N.scroll(x, y) : into === undefined ? N.elscroll(i, x, y, true) : N.elscroll(i, x, y, true, into); };
	if (how === 'auto') {
		how = el && N.computed(el, 'scroll-behavior') === 'smooth' ? 'smooth' : 'instant';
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
		[x, y] = !win ? into === undefined ? N.elscroll(i, x, y, true) : N.elscroll(i, x, y, true, into) : N.computed(el, '\0snapdest ' + Math.trunc(x) + ' ' + Math.trunc(y)).split(' ').map(Number);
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
				if (!win)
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

function winscroll(a, by, d = 0) {	// (d: a frame's document)
	const v = N.viewport(d), how = scrollhow(a[0]);
	let [x, y] = scrollargs(a);
	if (typeof x === 'object' && x)
		[x, y] = [x.left, x.top];
	x = x === undefined ? by ? 0 : v[2] : +x || 0;
	y = y === undefined ? by ? 0 : v[3] : +y || 0;
	const p = scrollgo(d, by ? v[2] + x : x, by ? v[3] + y : y, how, undefined, by ? 1 : 0);
	if (by)
		scrolledby(rootel(d), v[2], v[3], N.viewport(d).slice(2), v[2] + x, v[3] + y);
	return p;
}
function elscrollto(el, args, by) {
	const i = idof(el), [a, b] = scrollargs(args);
	let x, y;
	if (isviewportel(i)) {
		const vp = N.viewport(i);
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
	const p = scrollgo(isviewportel(i) ? framedoc(i) : i, x, y, how, undefined, by ? 1 : 0);
	if (by)
		scrolledby(i, ox, oy, isviewportel(i) ? N.viewport(i).slice(2) : N.elscroll(i, 0, 0, false), x, y);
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
const NAMEDTAGS = 'embed[name],form[name],img[name],object[name]', NAMEDTAG = new Set(['embed', 'form', 'img', 'object']);
function namedelement(k, d = document) {
	if (typeof k !== 'string' || k === '')
		return null;
	// (a frame of that name is its window; what it is called may be of its own scripts' saying)
	const fr = ['iframe', 'frame', 'object', 'embed'].flatMap((t) => N.descendants(idof(d), 'name', t)).filter((i) => isframe(i) && (FRAMERECS.has(i) ? FRAMERECS.get(i).name : N.attr(i, 'name')) === k);
	if (fr.length) {
		const w = wrap(fr.length === 1 ? fr[0] : fr.sort((a, b) => wrap(a).compareDocumentPosition(wrap(b)) & 4 ? -1 : 1)[0]);
		return w.contentWindow || w;
	}
	const e = d.getElementById(k), l = [];
	for (const x of d.querySelectorAll(NAMEDTAGS))
		if (N.ns(idof(x)) === 0 && x.getAttribute('name') === k && x !== e)
			l.push(x);
	if (e === null && l.length < 2)
		return l[0] || null;
	const all = d.querySelectorAll('[id="' + CSS.escape(k) + '"]');
	if (all.length + l.length === 1)
		return e;
	return live(d, 'named ' + k, () => {
		const ids = [...d.querySelectorAll('[id="' + CSS.escape(k) + '"],' + NAMEDTAGS)].map(idof);
		return ids.filter((i) => N.attr(i, 'id') === k || N.ns(i) === 0 && NAMEDTAG.has(N.name(i)) && N.attr(i, 'name') === k);
	}, {gen: byattrs});
}
var madebar, BAROF = new WeakMap();	// (a frame's window has bars of its own)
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
		// (a name a frame's script says is looked for in its own document)
		has(o, k) { return Reflect.has(o, k) || namedelement(k, (running() || {doc: null}).doc || undefined) !== null; },
		get(o, k, r) {
			if (Reflect.has(o, k))
				return Reflect.get(o, k, r);
			const f = framesrun && FRAMEOWN.get(r) || WINRECS.get(r), e = f && !f.doc ? null : namedelement(k, f ? f.doc : undefined);
			return e === null ? undefined : e;
		},
	});
}

// ---- the global object ----

document = wrap(1);
const location = new Location(KEY);
// (its members are its own and stay as they are: WebIDL's LegacyUnforgeable)
// (each does what it does to the page: one called of another object, as
// Location.prototype.reload is by a test of it, reloaded the page)
(strict(Location), strictops(Location), strict(History), strictops(History, {pushState: 2, replaceState: 2}));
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
	// what the engine asks of any node is no name of the page's: each
	// put in once there was a shadow tree looked the whole page over for
	// an element named _host, and could have had one
	hidden(Document.prototype, {_host: undefined, _shadowroot: undefined, _url: undefined, _sheets: undefined});
}
const localStorage = persistent('local'), sessionStorage = storage();
const customElements = ceglobal = new CustomElementRegistry(KEY);

Object.setPrototypeOf(Window.prototype, namedproperties(EventTarget.prototype));
Object.setPrototypeOf(G, Window.prototype);
if (!INWORKER)
	N.fixproto(G);

globals({
	window: G, self: G, frames: G, parent: G, top: G,
	EventTarget, Event, UIEvent, MouseEvent, PointerEvent, WheelEvent, KeyboardEvent, FocusEvent, InputEvent,
	CompositionEvent, Touch, TouchList, TouchEvent, CustomEvent, ErrorEvent, MessageEvent, PageTransitionEvent, PageRevealEvent, PageSwapEvent, PopStateEvent,
	HashChangeEvent, DeviceMotionEvent, DeviceOrientationEvent, ProgressEvent, SubmitEvent, TextEvent, SnapEvent, ContentVisibilityAutoStateChangeEvent, AnimationEvent, TransitionEvent, StorageEvent,
	PromiseRejectionEvent, CloseEvent, BeforeUnloadEvent, SecurityPolicyViolationEvent, DOMException, QuotaExceededError,
	Node, Element, HTMLElement, ...SVGCLASSES, MathMLElement, CharacterData, Text,
	CDATASection, Comment, ProcessingInstruction, DocumentType, DocumentFragment, ShadowRoot, Document, HTMLDocument,
	XMLDocument, Attr, NamedNodeMap, NodeList, HTMLCollection, HTMLAllCollection, DOMTokenList, DOMStringMap, CSSStyleDeclaration, CSSStyleProperties, CSSFontFaceDescriptors, CSSPositionTryDescriptors, CSSFunctionDescriptors, StyleSheetList, DOMRect,
	DOMRectReadOnly, MutationObserver, WebKitMutationObserver: MutationObserver, MutationRecord,
	IntersectionObserver, IntersectionObserverEntry, ResizeObserver, ResizeObserverEntry, ResizeObserverSize, PerformanceObserver, PerformanceEntry, PerformanceResourceTiming, PerformancePaintTiming, CustomElementRegistry,
	DOMImplementation, AbstractRange, Range, StaticRange, OpaqueRange, Highlight, HighlightRegistry, Selection, TreeWalker, NodeIterator, NodeFilter, Location, History, Storage, Window,
	FontFace, FontFaceSet, StyleSheet, CSSStyleSheet, MediaList, CSSRuleList, CSSRule, CSSGroupingRule, CSSStyleRule, CSSNestedDeclarations, CSSConditionRule, CSSMediaRule,
	CSSSupportsRule, CSSContainerRule, CSSLayerBlockRule, CSSLayerStatementRule, CSSScopeRule, CSSStartingStyleRule, CSSImportRule, CSSNamespaceRule,
	CSSFontFaceRule, CSSPageRule, CSSMarginRule, CSSPageDescriptors, CSSKeyframesRule, CSSKeyframeRule, CSSCounterStyleRule, CSSPropertyRule, CSSPositionTryRule, CSSFunctionRule, CSSFunctionDeclarations,
	CSSFontPaletteValuesRule, CSSFontFeatureValuesRule, CSSFontFeatureValuesMap, CSSViewTransitionRule,
	DOMPoint, DOMPointReadOnly, DOMRectList, DOMQuad, DOMMatrix, DOMMatrixReadOnly, WebKitCSSMatrix: DOMMatrix,
	URL, webkitURL: URL, URLSearchParams, URLPattern, Origin, TextEncoder, TextDecoder, Blob, File, FileReader, FormData, Headers, Request,
	Response, ReadableStream, ReadableStreamDefaultReader, ReadableStreamBYOBReader, ReadableStreamDefaultController, ReadableByteStreamController, ReadableStreamBYOBRequest,
	WritableStream, WritableStreamDefaultWriter, WritableStreamDefaultController, TransformStream, TransformStreamDefaultController,
	ByteLengthQueuingStrategy, CountQueuingStrategy, TextEncoderStream, TextDecoderStream, CompressionStream, DecompressionStream, FormDataEvent, XPathResult, XPathExpression, XPathEvaluator,
	AbortController, AbortSignal, Observable, Subscriber, XMLHttpRequest, XMLHttpRequestEventTarget,
	XMLHttpRequestUpload, MediaQueryList, MessageChannel, MessagePort, BroadcastChannel, Worker, SharedWorker, DOMParser,
	XMLSerializer, Image, Option, Audio, HTMLUnknownElement,
	document, location, history, navigator, performance, console, crypto, localStorage,
	sessionStorage, customElements, CSS, trustedTypes, TrustedHTML, TrustedScript, TrustedScriptURL, TrustedHTMLParserOptions, TrustedTypePolicy, TrustedTypePolicyFactory, Screen, VisualViewport, MediaQueryListEvent,
	setTimeout: (f, ms = 0, ...args) => settimer(f, ms, args, false),
	setInterval: (f, ms = 0, ...args) => settimer(f, ms, args, true),
	clearTimeout: (id = 0) => { TIMERS.delete(+id); },
	clearInterval: (id = 0) => { TIMERS.delete(+id); },
	requestAnimationFrame, cancelAnimationFrame, requestIdleCallback,
	cancelIdleCallback, IdleDeadline, Performance, PerformanceMark, PerformanceMeasure, PerformancePaintTiming, PerformanceNavigationTiming, PerformanceTiming,
	PerformanceNavigation, PerformanceServerTiming, PerformanceObserverEntryList, EventCounts,
	queueMicrotask(f) {
		if (typeof f !== 'function')
			throw new TypeError("Failed to execute 'queueMicrotask' on 'Window': The callback provided as parameter 1 is not a function.");
		Promise.resolve().then(() => { try { f(); } catch (x) { report(x); } });
	},
	structuredClone,
	fetch, atob, btoa, matchMedia, postMessage,
	getComputedStyle: (el, pseudo) => computedstyle(nodeid(el), pseudo),
	getSelection: () => selof(1),
	scrollTo(...a) { return promised(() => winscroll(a, false)); },
	scroll(...a) { return promised(() => winscroll(a, false)); },
	scrollBy(...a) { return promised(() => winscroll(a, true)); },
	alert(m) { N.log('alert: ' + str(m === undefined ? '' : m)); },
	confirm(m) { N.log('confirm: ' + str(m === undefined ? '' : m)); return false; },
	prompt(m) { N.log('prompt: ' + str(m === undefined ? '' : m)); return null; },
	print() {}, stop() {}, focus() {}, blur() {}, close() {},
	...Object.fromEntries(['moveTo', 'moveBy', 'resizeTo', 'resizeBy'].map((k) => [k, ({[k](x, y) {
		if (arguments.length < 2)
			throw new TypeError("Failed to execute '" + k + "' on 'Window': 2 arguments required, but only " + arguments.length + ' present.');
	}})[k]])),
	reportError(e) { opneeds('reportError', 'Window', 1, arguments.length); report(e); },
	captureEvents() {}, releaseEvents() {},
	name: '', status: '', closed: false, opener: null, length: 0, frameElement: null,
	isSecureContext: true, crossOriginIsolated: false, originAgentCluster: false,
	external: new External(KEY),
	styleMedia: {type: 'screen', matchMedium: () => false},
});
if (!INWORKER) {	// (strings, whatever they are given)
	let windowname = '', windowstatus = '';
	// (what is the window's own is asked of it: or of nothing, as a bare name is)
	const mine = (w) => {
		if (w !== undefined && w !== null && w !== G && !FRAMEWINS.has(w))
			throw new TypeError('Illegal invocation');
	};
	const attribute = (k, get, set) => defineProperty(G, k, {get: getter(k, function () { mine(this); return get(); }).get,
		set: set && setter(k, function (v) { mine(this); set(v); }), enumerable: true, configurable: true});
	attribute('name', () => windowname, (v) => { windowname = str(v); });
	attribute('status', () => windowstatus, (v) => { windowstatus = str(v); });
	for (const k of ['navigator', 'crypto', 'customElements', 'history', 'closed', 'frameElement', 'originAgentCluster', 'trustedTypes']) {
		const v = G[k];
		attribute(k, () => v);
	}
	class BarProp {
		constructor(key) {
			if (key !== KEY)
				throw new TypeError('Illegal constructor');
		}
		get visible() { const r = BAROF.get(this); return !(r && r.gone); }
	}
	strict(BarProp);
	madebar = (r) => { const b = new BarProp(KEY); BAROF.set(b, r); return b; };
	globals({BarProp});
	const replaced = (k, v) => attribute(k, () => v, (x) => defineProperty(G, k, {value: x, writable: true, configurable: true, enumerable: true}));
	for (const k of ['locationbar', 'menubar', 'personalbar', 'scrollbars', 'statusbar', 'toolbar'])
		replaced(k, new BarProp(KEY));
	for (const k of ['self', 'frames', 'parent', 'opener', 'length', 'external', 'performance', 'scheduler'])
		replaced(k, G[k]);
	replaced('clientInformation', navigator);
	const NOARGS = ['alert', 'confirm', 'prompt'], ONEARG = ['getComputedStyle', 'postMessage'];
	for (const k of [...NOARGS, ...ONEARG, 'print', 'stop', 'focus', 'blur', 'close', 'open', 'getSelection', 'captureEvents', 'releaseEvents',
		'moveTo', 'moveBy', 'resizeTo', 'resizeBy', 'scroll', 'scrollTo', 'scrollBy']) {
		const f = G[k], later = k.startsWith('scroll'), g = {[k](...a) {
			if (later && this !== undefined && this !== null && this !== G)
				return Promise.reject(new TypeError('Illegal invocation'));
			mine(this);
			if (k === 'focus' && this && this !== G)
				return windowfocus(this);
			return f(...a);
		}}[k];
		defineProperty(g, 'length', {value: NOARGS.includes(k) ? 0 : ONEARG.includes(k) ? 1 : f.length, configurable: true});
		defineProperty(G, k, {value: g, writable: true, configurable: true, enumerable: true});
	}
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

for (const C of [URLPattern, StyleSheet, CSSStyleSheet, MediaList, CSSRuleList, MediaQueryList, Screen, VisualViewport, CSSRule, CSSGroupingRule, CSSStyleRule, CSSConditionRule, CSSMediaRule,
	CSSSupportsRule, CSSContainerRule, CSSLayerBlockRule, CSSLayerStatementRule, CSSScopeRule, CSSImportRule, CSSNamespaceRule, CSSFontFaceRule, CSSPageRule, CSSMarginRule,
	CSSKeyframesRule, CSSKeyframeRule, CSSCounterStyleRule, CSSPropertyRule, CSSPositionTryRule, CSSFontPaletteValuesRule, CSSFontFeatureValuesRule,
	Crypto, NodeIterator, TreeWalker])
	strict(C);
strictops(Crypto);
strictops(NodeIterator);
strictops(DOMImplementation, {createHTMLDocument: 0});
strictops(MutationObserver, {observe: 1});
strictops(FontFaceSet, {}, 'load');
strict(Document, 0, false);
strict(FontFace, 2);
strictops(FontFace, {}, 'load');
strict(FontFaceSetLoadEvent, 1);
strict(DOMException);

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
function prefetch(url, mode, again = false) {	// (again: for another document, which may have it only if it says it keeps)
	const key = mode + url;
	let e = PREFETCH.get(key);
	if (e && (!again || !e.r || !/^https?:/.test(url) || /^(cache-control:[^\n]*(max-age=[1-9]|immutable)|last-modified:|etag:|expires:)/im.test(e.r.header || '')))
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
	const type = scripttype(i), src = scriptsrc(i);
	let text = src === null ? scripttext(i) : '';
	if (type === null || src === null && text === '' || !parser && !connected(i))
		return undefined;
	if (TTNEEDED && src === null && (TTSCRIPT.get(i) ?? (parser ? text : '')) !== text)
		try {
			text = ttpassed('Script', text, (N.ns(i) === 1 ? 'SVG' : 'HTML') + 'ScriptElement text', wrap(i));
		} catch (x) {
			return undefined;
		}
	if (parser)
		PARSERSCRIPT.add(i);
	STARTED.add(i);
	if (type === 'classic' && N.ns(i) === 0 && N.attr(i, 'nomodule') !== null)
		return undefined;
	if (src === null && cspinline('script-src-elem', i, text))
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
	const csp = {nonce: String(wrap(e.i).nonce || ''), integrity: e.integrity, parser: PARSERSCRIPT.has(e.i), el: wrap(e.i)};
	if (e.src !== null && cspscript(e.url, csp)) {
		e.url = null;	// (as one that does not come)
		return told();
	}
	if (e.type === 'classic') {
		if (e.src === null)
			return told();
		const p = prefetch(e.url, scriptmode(e.i)), got = (r) => {
			e.r = r;
			if (r.url !== e.url && cspscript(r.url, {...csp, sent: true}))
				e.url = null;
			e.ready = true;
			done();
		};
		return p.r ? queuetask(() => got(p.r)) : p.then.push(got);
	}
	(async () => {
		const opts = {creds: e.creds, nonce: csp.nonce, asked: e.url};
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
	if (GONESCRIPTS.has(i))
		return;
	if (W[i] && docof(i) !== document)
		return;	// (it is another document's now)
	if (!INWORKER)
		cspmetas();
	const r = e.r;
	let ok = e.type === 'module' ? e.rec !== null : !from || e.url !== null && r.ok && !scriptblocked(r);
	if (ok && r && e.integrity !== '' && !integral(e.integrity, r.body)) {
		N.log(`a script was not run: ${e.url}: its integrity is not what was asked for`);
		ok = false;
	}
	if (!ok)
		return fire(wrap(i), 'error', {});
	if (r && !INWORKER && CSPS.length)
		csphashes(e.url || r.url, r.body, (N.ns(i) === 0 && N.attr(i, 'crossorigin') !== null) || origin(parseurl(r.url)) === origin(parseurl(pageurl)));
	saidnonce(e);
	const prev = currentScript, writes = nowrites, ops = ceops, queue = CEQUEUE;
	ceops = 0;	// (what it does is told of as it does it, not with what put it in)
	CEQUEUE = [];
	currentScript = e.type === 'classic' && !inshadow(i) ? wrap(i) : null;
	nowrites = e.type === 'module' || from && (e.async || e.waits || !PARSERSCRIPT.has(i));
	try {
		if (e.type === 'module')
			runmodule(e.rec);
		else {
			// (what import() in it is of, where its address does not say: modules.js)
			const url = from ? r.url : pageurl, base = from ? url : baseurl(), sent = !INWORKER && /^use-credentials$/i.test(N.attr(i, 'crossorigin') || '');
			const [bad, v] = N.eval(from ? bodychars(r.body, charsetof(r.header) || e.charset || document.characterSet) : e.text, url, sent ? base + CREDSENT : base === url ? undefined : base);
			if (bad)
				// (one sent on may have been by another origin, which is not known here)
				report(v, G, from && !INWORKER && N.attr(i, 'crossorigin') === null && /^http/.test(e.url || '') && (r.url !== e.url || origin(parseurl(r.url)) !== pageorigin()));
		}
		if (top)
			N.drain();
	} finally {
		(currentScript = prev, nowrites = writes, ceops = ops, CEQUEUE = queue);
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
// (ctx: the context element or its name; one of SVG or MathML has what
// is in it of its namespace, and CDATA sections)
function fragparse(s, ctx, as) {
	const l = fragparsed(s, ctx, as);
	const tmpl = typeof ctx === 'number' && N.name(ctx) === 'template' && N.ns(ctx) === 0;
	if (CEREG.size && typeof ctx === 'number' && !tmpl) {	// (what is made in a tree is of the registry of what it is made in)
		const reg = cereg(ctx);
		if (!reg || reg._at !== docofid(ctx))
			for (const n of l)
				if (N.kind(n) === ELEMENT)
					for (const e of [n, ...N.descendants(n, 'name', '*')])
						CEREG.set(e, reg);
	}
	if (/customelementregistry/i.test(s))
		for (const n of l)
			if (N.kind(n) === ELEMENT) {
				N.attr(n, 'customelementregistry') !== null && cenone([n, ...N.descendants(n, 'name', '*')]);
				cenones(n);
			}
	if (ceops > 0 && (CUSTOM.size || CESCOPED.size) && typeof ctx === 'number' && !tmpl && (!scriptless(ctx) || FRAMEDOCS.has(docofid(ctx)) && !inert(ctx))) {	// (made what they are as this is done: HTML 13.2.6.1)
		if (docofid(ctx) !== 1)
			for (const n of l)
				ownedby(n, docof(ctx));
		for (const n of l)
			if (N.kind(n) === ELEMENT)
				for (const e of [n, ...N.descendants(n, 'name', '*')])
					if (ceextends || N.name(e).indexOf('-') > 0) {
						const d = cedef(e);
						d && ceupgrade(e, d);
					}
	}
	return l;
}
// [CEReactions]: what they make is told of when they are done
function reacting(P, name) {
	const d = Object.getOwnPropertyDescriptor(P, name), k = d.set ? 'set' : 'value', f = d[k];
	const g = k === 'set' ? setter(name, function (v) { ceops++; try { f.call(this, v); } finally { cedone(); } }) :
		{[name](...a) { ceops++; try { return f.apply(this, a); } finally { cedone(); } }}[name];
	if (k === 'value')
		defineProperty(g, 'length', {value: f.length, configurable: true});
	defineProperty(P, name, {...d, [k]: g});
}
for (const [P, l] of [[Element.prototype, ['innerHTML', 'outerHTML', 'insertAdjacentHTML']], [ShadowRoot.prototype, ['innerHTML']], [Range.prototype, ['createContextualFragment']]])
	for (const k of l)
		reacting(P, k);
let ASHTML = false;	// markup is HTML even in an XML document (setHTML and its like)
// (as: the name of what it is parsed as in, if that is not ctx's own)
function fragparsed(s, ctx, as) {
	if (typeof ctx === 'number' && isxml(ctx) && !ASHTML)
		return fragxml(s, ctx);
	let name = ctx, ns = 0, enc = '', flags = 0;
	if (typeof ctx === 'number') {	// (what is in a shadow tree or a fragment: a <div>'s, as it were)
		const el = N.kind(ctx) === ELEMENT;
		[name, ns] = el ? [as || N.name(ctx), N.ns(ctx)] : [as || 'div', 0];
		// (a template's, by setHTML and its like, is by its own
		// document's scripts, not by what its content is of; its
		// innerHTML is not: escaping.html, stream-tokenizer-context.html)
		const own = ASHTML && ns === 0 && name === 'template' && !(CONTENTS.size && CONTENTS.has(treeroot(ctx)));
		flags = own && docof(ctx) === document || !noscripting(ctx) ? 0 : 1;
		if (ns === 0)
			for (let i = ctx; i; i = N.parent(i))
				if (N.kind(i) === ELEMENT && N.name(i) === 'form' && N.ns(i) === 0) {
					flags |= 2;
					break;
				}
		if (docof(ctx).compatMode === 'BackCompat')
			flags |= 4;
		if (ns === 2)
			enc = N.attr(ctx, 'encoding') || '';
	}
	const nodes = N.fragment(s, name, ns, flags, enc);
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
	if (TTNEEDED)	// (their text is as the markup had it)
		for (const n of nodes)
			for (const d of N.kind(n) === ELEMENT ? [n, ...N.descendants(n, 'name', 'script')] : [])
				if (N.name(d) === 'script')
					TTSCRIPT.set(d, scripttext(d));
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
	const d = FRAMEDOCS.size ? framedoc(i) : 0;
	if (d)
		return framescriptin(d, i);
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
	scriptran(e.i);
}
const SCRIPTRAN = new Map();	// script -> what is done once it has run (a stream of markup that waits for it)
function scriptran(i) {
	const f = SCRIPTRAN.get(i);
	if (f)
		(SCRIPTRAN.delete(i), f());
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
	if (src === null || NOTATTRS.has(type))
		return undefined;
	if (noscriptsof(el))	// (a document no window shows: nothing is compiled there, HTML 8.1.8.1)
		return undefined;
	const key = src;
	let cache = ATTRHANDLERS.get(t);
	if (!cache)
		ATTRHANDLERS.set(t, cache = new Map());
	const c = cache.get(type);
	if (c && c[0] === key)
		return c[1];
	const f = inlinehandler(t === G ? null : el, 'on' + lower(type), src, t === G || N.ns(idof(el)) === 0 && (N.name(idof(el)) === 'body' || N.name(idof(el)) === 'frameset'));
	cache.set(type, [key, f]);
	return f;
}
const ATTRHANDLERS = new WeakMap();
const NOTATTRS = new Set(['readystatechange', 'visibilitychange', 'DOMContentLoaded', 'fullscreenchange', 'fullscreenerror', 'pointerlockchange']);	// (properties alone)
const noscriptsof = (el) => isnode(el) && el.ownerDocument !== document && !(framesrun && framewith(el));
const framewith = (el) => { const r = FRAMEDOCS.get(framedoc(idof(el))); return r && r.env && r.envdoc === r.doc && !keptto(r) ? r : null; };	// the frame whose scripts run, that it is in
function hasattrhandler(t, type) {	// whether an attribute gives t a handler for type, compiled or not
	const el = t === G ? WINDOWEVENTS.includes(type) || WINDOWSTOO.includes(type) ? document && document.body : null : isnode(t) && N.kind(idof(t)) === ELEMENT ? t : null;
	return !!el && N.attr(idof(el), 'on' + lower(type)) !== null;
}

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
			return isdisabled(i) && !(!PRESSED.has(ev) && ['checkbox', 'radio'].includes(lowtype(i))) ? 0 : i;	// (one a script made does change these)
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
		const to = indocument(i) ? opensin(i, 'target') : null;
		if (to === G) {
			if (framedoc(i) ? parseurl(href, w.baseURI) : resolve(href) !== null)
				navigate(framedoc(i) ? serialize(parseurl(href, w.baseURI)) : href, false);
		} else if (to !== null && N.attr(i, 'download') !== null && !/^https?:/i.test(serialize(parseurl(href, w.baseURI) || pageparsed()))) {
			// (a frame does not go to what is to be saved, and a script saves nothing)
			console.warn('download: not saved from a frame: ' + href);
		} else if (to !== null) {
			const u = parseurl(href, w.baseURI);
			if (u && to.doc && framefragment(to, serialize(u), false))
				;	// (a place in what it shows)
			else if (u && !isjsurl(serialize(u)))
				(framesend(to, serialize(u)), to.refer = referred(docof(i), /(^|\s)noreferrer(\s|$)/i.test(N.attr(i, 'rel') || '') ? 'no-referrer' : N.attr(i, 'referrerpolicy') || ''));
			else if (u && to.doc)
				framejs(to, serialize(u));
		} else if (connected(i) && (href.startsWith('#') || scripturl(href)) && resolve(href) !== null)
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
	if (f && !indocument(i))
		return;
	if (!f || t !== 'reset' && t !== 'submit' && t !== 'image') {
		// a control that sends or resets no form leaves the click to the
		// link it is in too, as browsers have it (whatwg/html 10032)
		const a = w.closest('a[href]');
		if (t === 'file' || t === 'color')	// (each has its own window asked for: the person's leave to is used)
			consumeactivation();
		if (a && !/^(file|color)$/.test(t))
			activate(idof(a), ev, same, target);
		return;
	}
	if (t === 'reset' && f)
		f.reset();
	else if ((t === 'submit' || t === 'image') && f && asksend(idof(f), i))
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
let bypointer = 0;	// the document the pointer moved the focus in last, no key since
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
	for (let p = i, q; (q = N.parent(p)) && p !== c; p = q)	// (its host's shadow tree has no slot for it)
		if (W[q] && W[q]._shadowroot && !assignedslot(p, W[q]._shadowroot))
			return true;
	for (let p = i; p && p !== c; p = flatup(p))
		if (N.kind(p) === ELEMENT && N.computed(p, 'display') === 'none')
			return true;
	return false;
}
function canfocus(i) {
	const nm = N.name(i);
	if (nm === 'input' && N.ns(i) === 0 && lowtype(i) === 'hidden')
		return false;
	if (N.ns(i) === 1)	// what is in an svg's definitions is not rendered (SVG 2 §16.1.1)
		for (let p = i; p && N.kind(p) === ELEMENT && N.ns(p) === 1; p = N.parent(p))
			if (UNDRAWNSVG.has(N.name(p)))
				return false;
	if (hastab(i) || W[i] && W[i]._shadowroot && W[i]._shadowroot._delegates || (N.attr(i, 'contenteditable') ?? 'false') !== 'false')
		return true;
	switch (nm) {
	case 'select':
		if (!dropsdown(i) && isbased(i))
			return false;	// (a list box's options are)
	case 'input': case 'textarea':
		return !isdisabled(i);
	case 'button':
		return !isdisabled(i) && !pickbutton(i);
	case 'a': case 'area':
		return N.attr(i, 'href') !== null || N.attr(i, 'xlink:href') !== null;
	case 'iframe': case 'object': case 'embed':
		return true;
	case 'summary': {	// (its details' own alone)
		const p = N.parent(i);
		return p !== 0 && N.kind(p) === ELEMENT && N.name(p) === 'details' && N.ns(p) === 0 && N.children(p, true).find((c) => N.name(c) === 'summary') === i;
	}
	case 'details':	// (with no summary of its own it is given one)
		return N.ns(i) === 0 && !N.children(i, true).some((c) => N.name(c) === 'summary');
	case 'audio': case 'video':
		return N.attr(i, 'controls') !== null;
	case 'option':
		return inpicker(i) !== 0 && optionworks(i);
	}
	return false;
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
		if (hastab(p) || edithost(p) === p || ['input', 'select', 'textarea', 'button', 'a', 'area', 'summary', 'iframe', 'option'].includes(nm) && canfocus(p) && !isdisabledctl(p))
			return p;
	}
	return 0;
}

const KEYNAMES = {8: 'Backspace', 9: 'Tab', 10: 'Enter', 13: 'Enter', 27: 'Escape', 127: 'Delete', 0xf00e: 'ArrowUp',
	0x80: 'ArrowDown', 0xf011: 'ArrowLeft', 0xf012: 'ArrowRight', 0xf00d: 'Home', 0xf018: 'End', 0xf00f: 'PageUp',
	0xf013: 'PageDown'};

// the element the pointer was last over, and it with its ancestors,
// a shadow tree's host after its root
let over = 0, overin = 0;	// (overin: where what it was over was, once that has been taken out)
let lastat = null;	// where it was last heard to be
// the pointer goes from what it was over to i: what each is told
function boundary(i, init) {
	const prev = over && indocument(over) ? over : 0, was = prev || (overin && indocument(overin) ? overin : 0);
	if (i === prev && !overin)
		return;
	over = i;
	overin = 0;
	const from = overchain(was), to = overchain(i);
	const still = Object.assign({}, init, {bubbles: false, cancelable: false, composed: false});
	init = Object.assign({}, init);
	const say = (n, type, init, C) => fire(wrap(n), type, C === PointerEvent ? {...init, button: -1} : init, C);
	if (was) {
		init.relatedTarget = still.relatedTarget = i ? wrap(i) : null;
		const each = (C, out, leave) => {
			if (prev)
				say(prev, out, init, C);
			for (const e of from)
				if (!to.includes(e))
					say(e, leave, still, C);
		};
		each(PointerEvent, 'pointerout', 'pointerleave');
		each(MouseEvent, 'mouseout', 'mouseleave');
	}
	if (i) {
		init.relatedTarget = still.relatedTarget = was ? wrap(was) : null;
		const each = (C, over, enter) => {
			say(i, over, init, C);
			for (const e of to.slice().reverse())
				if (!from.includes(e))
					say(e, enter, still, C);
		};
		each(PointerEvent, 'pointerover', 'pointerenter');
		each(MouseEvent, 'mouseover', 'mouseenter');
	}
}
// element i, or what it was in if a listener has taken it out
// each move, to a page that hears of them as they come (Pointer Events
// 3); what hears it may take the pointer, or let it go.  Where the move
// itself is then told of; i, where the pointer is
const rawhears = (i) => [G, document, ...overchain(i).map(wrap)].some((t) => HANDLERS.get(t)?.get('pointerrawupdate') || [...LISTENERS.get(t)?.get('pointerrawupdate') || []].some((l) => !l.removed));
function rawmove(at, i, init) {
	if (!rawheard || !at || !indocument(at) || !rawhears(at))
		return stillat(at);
	const had = CAPTURED;
	fire(wrap(at), 'pointerrawupdate', {...init, detail: 0}, PointerEvent);
	capturing();
	const to = CAPTURED ? idof(CAPTURED) : had ? stillat(i) : stillat(at);
	if (to && to !== at)
		boundary(to, {...init, detail: 0});
	return to;
}
const stillat = (i) => i && indocument(i) ? i : overin && indocument(overin) ? overin : 0;
// what it was over goes: it is over what that was in (UI Events 4.3)
function overgone(n, p) {
	if (over && (over === n || seeninside(n, over))) {
		over = 0;
		overin = N.kind(p) === ELEMENT ? p : W[p] instanceof ShadowRoot ? idof(W[p]._host) : 0;
		overin && atframe();
	} else if (overin && (overin === n || seeninside(n, overin)))
		overin = N.kind(p) === ELEMENT ? p : 0;
}

// ---- pointer capture (Pointer Events 4): an element has the pointer's events while its button is down ----

let CAPTURE = null, CAPTURED = null;	// the element that is to have it, and the one that has
const POINTERS = new Set([1]);	// (the mouse's: the one there is)
function capturing() {	// before a pointer event is told of: whose it is now
	if (CAPTURE && !CAPTURE.isConnected)
		CAPTURE = null;
	const init = {bubbles: true, composed: true, view: G, button: -1, buttons: (downat ? 1 : 0) | othersheld};
	if (CAPTURED && CAPTURED !== CAPTURE) {
		const t = CAPTURED.isConnected ? CAPTURED : document;
		CAPTURED = null;
		fire(t, 'lostpointercapture', init, PointerEvent);
	}
	if (CAPTURE && CAPTURE !== CAPTURED) {
		CAPTURED = CAPTURE;
		fire(CAPTURED, 'gotpointercapture', init, PointerEvent);
	}
}
function pointerid(el, what, id, n) {
	idof(el);
	opneeds(what, 'Element', 1, n);
	id = +id | 0;
	if (what !== 'hasPointerCapture' && !POINTERS.has(id))
		throw domerr('NotFoundError', `Failed to execute '${what}' on 'Element': No active pointer with the given id is found.`);
	return id;
}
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

// edit.js
// keys.js
// drag.js
// touch.js
// internals.js
// partial.js
// sanitizer.js
// xml.js

// what the person did, in the page or in a frame the page's scripts reach
function hostevent(kind, node, x, y, key) {
	if (kind === 'key' && node > 0 && FRAMEDOCS.has(node)) {	// (typed in that frame: for what of it has the focus)
		const f = wrap(node);
		node = focused && framedoc(focused) === node ? 0 : f.body ? idof(f.body) : 0;
		if (!node && !(focused && framedoc(focused) === idof(f)))
			return false;
	}
	const i = FRAMEDOCS.size ? element(node > 0 ? node : 0) || focused : 0, on = i && kind === 'key' ? FRAMERECS.get(i) : null, d = on && on.doc ? idof(on.doc) : i ? framedoc(i) : 0;
	return d ? inframe(d, () => hosted(kind, node, x, y, key)) : hosted(kind, node, x, y, key);
}
function hosted(kind, node, x, y, key) {
	if (kind === 'click' || kind === 'key' && key !== 27) {
		activated = N.now();
		everactive = true;
		watchused();
	}
	if (kind === 'click')
		for (let p = element(node); p; p = N.parent(p))
			if (N.name(p) === 'select' && N.ns(p) === 0) {	// (it may open: pickerbased)
				pickerwatch = p;
				pickerwas = pickerlook(p);
				settimer(pickerbased, 0, [], false);
				break;
			}
	switch (kind) {
	case 'move': {
		const i = element(node);
		const [, , sx, sy] = N.viewport();
		const init = {...pointinit(x, y, downat ? 1 : 0), detail: 0, movementX: lastat ? x - lastat[0] : 0, movementY: lastat ? y - lastat[1] : 0};
		lastat = [x, y];
		if (dragmove(i, init))
			return false;
		capturing();
		const at = CAPTURED ? idof(CAPTURED) : i;
		interestat('hover', i);
		boundary(at, init);
		if (at) {
			let to = rawmove(at, i, {...init, button: -1});
			to && fire(wrap(to), 'pointermove', {...init, button: -1}, PointerEvent);
			if ((to = stillat(to)))
				fire(wrap(to), 'mousemove', init, MouseEvent);
			if (dragging)
				dragcaret(i, x - sx, y - sy);
		}
		return false;
	}
	case 'button':
		return otherbutton(element(node) || rootel(), x, y, ...key.split(' ').map(Number));
	case 'touch':
		return finger(node, x, y, ...key.split(' '));
	case 'wheel': {
		const i = element(node) || rootel(), [dx, dy] = key.split(' ').map(Number);
		return !!i && !fire(wrap(i), 'wheel', Object.assign(pointinit(x, y, downat ? 1 : 0), {cancelable: maytakewheel(i), detail: 0, deltaX: dx, deltaY: dy, deltaMode: 0}), WheelEvent);
	}
	case 'press':
		try {
			if (x < 0 && drag && drag.target && connected(drag.target))
				return release(drag.target, drag.px, drag.py);	// (come up where it was dragged to)
			if (node < 0) {	// (on a frame: its page's, and this one has the focus no more)
				if (focused && W[focused])
					W[focused].blur();
				return false;
			}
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
		if (pickerclicked(i, key === 1))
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
				if (scripturl(href)) {
					navigate(href);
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
		if (!asksend(node, x || 0))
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
		imgsized(0);
		mediareport();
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

// the shadow trees that documents came with, had by scripts: the page's, or a frame's
function shadowscame() {
	const roots = N.shadowroots();
	for (let k = 0; k + 2 < roots.length; k += 3) {
		if (W[roots[k + 1]] instanceof ShadowRoot)
			continue;
		const host = wrap(roots[k]), sr = wrap(roots[k + 1]);
		Object.setPrototypeOf(sr, ShadowRoot.prototype);
		const how = roots[k + 2].split(' ');
		hidden(sr, {_host: host, _mode: how[0] === 'closed' ? 'closed' : 'open', _delegates: how.includes('focus'), _slots: how.includes('manual') ? 'manual' : 'named', _clonable: how.includes('clone'), _serial: how.includes('serial'), _declared: true, _nullkept: how.includes('noreg')});
		hidden(host, {_shadowroot: sr});
		if (sr.referenceTarget !== null)
			REFTARGETS = true;
		if (how.includes('noreg'))
			cenone([idof(sr), ...N.descendants(idof(sr), 'name', '*')]);
		if (sr._mode === 'open')
			hidden(host, {_shadow: sr});
		SHADOWS.push(sr);
	}
}
// the page's load: its scripts in document order, each a task of its
// own (so that one slow script does not hold the page, and the page is
// drawn between them), then the load events
function start() {
	if (INWORKER)
		return;	// (its script comes in a message)
	// the shadow roots the page came with (declarative ones)
	shadowscame();
	for (const s of [1, ...SHADOWS.map(idof)])
		cenones(s), splittemplates(s);
	for (const s of N.descendants(1, 'name', 'select'))
		oneselected(s, s);
	navigationtiming();
	perfentry(new VisibilityStateEntry(KEY, {name: 'visible', entryType: 'visibility-state', startTime: 0, duration: 0}));
	for (const d of N.descendants(1, 'name', 'details'))
		if (N.ns(d) === 0)
			detailsin(d, true);
	importmaps();
	let before = 0, coming;	// (coming: whether a <meta> has a policy to say)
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
		if (u !== null && !(coming ??= cspcoming()) && !cspscript(u, {nonce: nonceof(s), el: wrap(s), integrity: N.attr(s, 'integrity') || '', parser: true}, true))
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
	timed('domInteractive');
	framesreached();
	framesmet();
	cspheard();
	if (!FACESOUT.size)
		fontsok(FONTS);
	fire(document, 'readystatechange', {});
}

function step() {
	let next;
	if (RESUMED) {
		if (LIVEAT)
			N.parser(2, LIVEAT);
		next = livenext();
	}
	LIVEAT = 0;
	for (const s of next === undefined ? N.descendants(1, 'name', 'script') : [])
		if (TOPARSE.has(s)) {
			if (!putoff(s)) {
				next = s;
				break;
			}
			putoffscript(s);
		}
	if (next === undefined) {
		// all parsed: then those put off until it was, in order
		N.parser(5);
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
	if (next < parsedto)	// (one that was written: the parser is at what wrote it)
		lastparsed = next;
	if (FRAMESAHEAD.length)
		framesreached();
	framesmet();
	if (CSPHELD.length)
		cspheard();
	expecting();
	TOPARSE.delete(LIVEAT = next);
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
	framesloaded();
	for (const t of ['object', 'embed'])
		for (const i of N.descendants(1, 'name', t))
			framewait(i);
	for (const i of [...N.descendants(1, 'name', 'video'), ...N.descendants(1, 'name', 'audio')]) {
		mediachanged(i);
		for (const t of N.descendants(i, 'name', 'track'))
			mediachanged(t);
	}
	for (const i of N.descendants(1, 'name', 'link'))
		linkwait(i, i > parsedto && 'read');
	for (const i of N.descendants(1, 'name', 'style'))
		stylewait(i);
	detailsread();
	timed('domContentLoadedEventStart');
	fire(document, 'DOMContentLoaded', {bubbles: true});
	timed('domContentLoadedEventEnd');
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
	if ((!N.image(0)[0] || PENDINGSCRIPTS.size || FRAMELOAD.size || SHEETSDUE.size || facesasked || [...LOOSEIMG.values()].some((d) => d.st === 0)) && Date.now() < until) {
		settimer(whole, 10, [until], false);
		return;
	}
	TIMERS.delete(imgtimer);
	imgask();	// (each picture's own load event before the window's)
	cspheard();
	readystate = 'complete';
	timed('domComplete');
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
	timed('loadEventStart');
	dispatchwindow(ev);
	timed('loadEventEnd');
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

// a promise a task left rejected with nothing to tell of it (HTML
// 8.1.4.7), looked at again in a task of its own; or (was no) one told of
// so that something has been told of since
let rejections = null;
function rejected(promise, reason, was, at) {	// (at: the global of the script it was in, if a frame's)
	if (!rejections) {
		rejections = [];
		queuetask(() => {
			const l = rejections;
			rejections = null;
			for (const [promise, reason, was, r] of l) {
				const at = r ? r.heard : G;	// (the window whose script it was: a frame's hears of its own, and one that has gone of none)
				if (r && r.gone) {
					was && N.handled(promise, true);
					continue;
				}
				if (!was) {
					fire(at, 'rejectionhandled', {promise, reason}, PromiseRejectionEvent);
					continue;
				}
				if (N.handled(promise))
					continue;
				const ev = trusted(new PromiseRejectionEvent('unhandledrejection', {cancelable: true, promise, reason}));
				if (dispatch(at, ev))
					N.log('Uncaught (in promise) ' + (reason instanceof Error ? (reason.stack && reason.stack.indexOf(reason.message) >= 0 ? reason.stack : reason.name + ': ' + reason.message) : inspect(reason, 1)));
				N.handled(promise, true);
			}
		});
	}
	rejections.push([promise, reason, was, at && WINFRAME.get(at) || null]);
}

// what the interfaces were given since they were made, as globals has it;
// their lengths, for those no page can construct; and what would answer
// for an object not its own
if (!INWORKER) {
	for (const C of new Set([Element, HTMLElement, FontFace, ...Object.values(HTMLCLASSES)]))
		N.shown(C.prototype, false, true);
	ofitsown(HTMLInputElement, 'height width size');
	ofitsown(HTMLTextAreaElement, 'selectionStart selectionEnd selectionDirection type');
	ofitsown(HTMLElement, 'contentEditable outerText attributeStyleMap');
	ofitsown(MathMLElement, 'attributeStyleMap');
	ofitsown(HTMLMediaElement, 'buffered currentSrc currentTime defaultPlaybackRate duration ended error networkState paused playbackRate played preservesPitch readyState seekable seeking textTracks volume');
	ofitsown(HTMLIFrameElement, 'contentDocument contentWindow');
	defineProperty(ProcessingInstruction, 'length', {value: 1, configurable: true});
	ofitsown(ShadowRoot, 'clonable delegatesFocus host mode serializable slotAssignment');
	ofitsown(Element, 'shadowRoot');
	ofitsown(Attr, 'name localName namespaceURI prefix specified ownerElement value');
}
for (const C of [AbortSignal, AbstractRange, Attr, CDATASection, XMLDocument, HighlightRegistry, MutationRecord, Crypto, CryptoKey, SubtleCrypto, DOMImplementation, DOMTokenList, DocumentFragment, FileList, FontFaceSet, HTMLCollection, HTMLElement, NamedNodeMap,
	Node, NodeIterator, NodeList, Performance, PerformanceEntry, PerformanceObserverEntryList, Selection, StyleSheetList, TextEvent, TouchList, TreeWalker, CSSStyleDeclaration,
	XMLHttpRequestEventTarget, XPathExpression, XPathResult, ReadableByteStreamController, ReadableStream, ReadableStreamBYOBRequest, ReadableStreamDefaultController, TransformStream,
	TransformStreamDefaultController, WritableStream, WritableStreamDefaultController])
	defineProperty(C, 'length', {value: 0, configurable: true});

// idl.js

const PLATFORM = new Set(Reflect.ownKeys(G));	// what the page's window has of ours

return {
	start,
	rejected,
	timer: timerfired,
	fetched, fetchhead, fetchpart, fetchend,
	event: hostevent,
	importcall,
	importmeta,
	message: gotmessage,
	framed: framecame,
	traversed,
	changed,
};
})
