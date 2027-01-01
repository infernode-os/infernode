// internals.js - what a web component says of itself to the browser and
// not to the page's markup (HTML 4.13.7, ElementInternals): its role and
// name, its states (:state()), and, of a form-associated one, its value,
// its form and whether it is as asked.  Put into dom.js, after drag.js.
//
// What the browser reads (aria.b, style.b) is in attributes markup cannot
// make: "\0role", "\0aria-label", "\0states".

const INTERNALS = new Map();	// element -> its ElementInternals
const FACE = (i) => N.kind(i) === ELEMENT && N.ns(i) === 0 && N.name(i).includes('-') && !!cedef(i)?.face;
const faces = (root) => { const r = []; for (const [name, d] of CUSTOM) if (d.face) r.push(...N.descendants(root, 'name', name)); return r; };

class CustomStateSet {
	constructor(key, i) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_i: i, _s: new Set()});
	}
	_said() {
		if (this._s.size)
			N.setattr(this._i, '\0states', ' ' + [...this._s].join(' ') + ' ');
		else
			N.delattr(this._i, '\0states');
	}
	get size() { return this._s.size; }
	add(v) { this._s.add(str(v)); this._said(); return this; }
	delete(v) { const r = this._s.delete(str(v)); this._said(); return r; }
	clear() { this._s.clear(); this._said(); }
	has(v) { return this._s.has(str(v)); }
	forEach(f, self) { for (const v of this._s) f.call(self, v, v, this); }
	values() { return this._s.values(); }
	entries() { return this._s.entries(); }
}
defineProperty(CustomStateSet, 'length', {value: 0, configurable: true});
hidden(CustomStateSet.prototype, {keys() { return this._s.values(); }, [Symbol.iterator]: CustomStateSet.prototype.values});

const notface = (what) => domerr('NotSupportedError', `Failed to execute '${what}' on 'ElementInternals': The target element is not a form-associated custom element.`);
function faced(o, what) {
	if (!FACE(o._i))
		throw notface(what);
	return o._i;
}
class ElementInternals {
	constructor(key, i) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_i: i, _states: null, _value: null, _flags: [], _message: '', _anchor: null, _validity: null});
	}
	get shadowRoot() { const el = wrap(this._i); return SHADOWS.find((s) => s.host === el) || null; }
	get states() { return this._states ||= new CustomStateSet(KEY, this._i); }
	get form() { return formseen(faced(this, 'form')); }
	get labels() {
		const i = faced(this, 'labels');
		return live(this, 'labels', () => selectabout(i, 'label').filter((l) => labelled(l) === i), {C: NodeList, gen: byattrs});
	}
	get willValidate() { return !barred(faced(this, 'willValidate')); }
	get validity() { return this._validity ||= new ValidityState(KEY, faced(this, 'validity')); }
	get validationMessage() { return this._flags.length || faced(this, 'validationMessage') < 0 ? this._message : ''; }
	setFormValue(value) {
		faced(this, 'setFormValue');
		if (!arguments.length)
			throw new TypeError("Failed to execute 'setFormValue' on 'ElementInternals': 1 argument required, but only 0 present.");
		this._value = value === null || value === undefined ? null : value instanceof FormData ? [...value] : value instanceof Blob ? value : str(value);
	}
	setValidity(flags = {}, message, anchor) {
		const i = faced(this, 'setValidity');
		const f = FAULTS.filter((k) => flags && flags[k]);
		if (f.length && (message === undefined || message === ''))
			throw new TypeError("Failed to execute 'setValidity' on 'ElementInternals': The second argument should not be empty if one or more flags in the first argument are true.");
		if (anchor !== undefined && !(anchor instanceof HTMLElement))
			throw new TypeError("Failed to execute 'setValidity' on 'ElementInternals': parameter 3 is not of type 'HTMLElement'.");
		if (anchor && !seeninside(i, idof(anchor)))
			throw domerr('NotFoundError', "Failed to execute 'setValidity' on 'ElementInternals': The Element provided is not a shadow-including descendant of the target.");
		this._flags = f;
		this._message = f.length ? str(message) : '';
		validgen = -1;
	}
	checkValidity() {
		const i = faced(this, 'checkValidity');
		return barred(i) || !this._flags.length || (fire(wrap(i), 'invalid', {cancelable: true}), false);
	}
	reportValidity() { return this.checkValidity(); }
}
globals({ElementInternals, CustomStateSet});

// an element's pseudo-element as an object (Pseudo-Elements 4 7), there
// whether or not a box of it is; one of each for as long as its element
const PSEUDOELS = new WeakMap();	// an element's, or one's of these, by their text
const PSEUDONAMES = /^::(before|after|marker|backdrop|scroll-marker|scroll-marker-group|details-content|checkmark|picker-icon|view-transition|scroll-button\((?:block-start|block-end|inline-start|inline-end|up|down|left|right)\))$/;
function pseudoel(from, el, type) {
	type = lowascii(str(type));
	const sub = from !== el;
	if (!PSEUDONAMES.test(type) || sub && !(type === '::marker' && (from._text === '::before' || from._text === '::after')) ||
	    type === '::view-transition' && el !== document.documentElement)
		return null;
	let m = PSEUDOELS.get(from);
	if (!m)
		PSEUDOELS.set(from, m = new Map());
	let p = m.get(type);
	if (!p)
		m.set(type, p = new CSSPseudoElement(KEY, from, el, type));
	return p;
}
class CSSPseudoElement {
	constructor(key, from, el, text) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_from: from, _el: el, _text: text});
	}
	get type() { return this._text.replace(/\(.*/, ''); }
	get element() { return this._el; }
	get parent() { return this._from; }
	get selectorText() { return this._text; }
	pseudo(type) {
		strictly(this, CSSPseudoElement);
		if (!arguments.length)
			throw new TypeError("Failed to execute 'pseudo' on 'CSSPseudoElement': 1 argument required, but only 0 present.");
		return pseudoel(this, this._el, type);
	}
}
strict(CSSPseudoElement);
globals({CSSPseudoElement});
// the one a click, say, was on, of the element it is told of: nothing
// once that is another (retargeted), nor once it has been
function pseudotarget(ev) {
	const p = ev._path;
	if (!ev._current || !ev.isTrusted || !p || ev._target !== p[0] || typeof ev.clientX !== 'number' || !isnode(p[0]))
		return null;
	if (ev._ptarget === undefined) {
		const [, , sx, sy] = N.viewport(), i = idof(p[0]);
		let q = p[0];
		for (const t of N.computed(i, '\0pseat ' + Math.floor(ev.clientX + sx) + ' ' + Math.floor(ev.clientY + sy)).split(' '))
			if (t && q)
				q = pseudoel(q, p[0], t);
		hidden(ev, {_ptarget: q === p[0] ? null : q});
	}
	return ev._ptarget;
}
function seeninside(i, e) {
	for (let p = e; p; ) {
		if (p === i)
			return true;
		const w = W[p];
		p = w && w._host ? idof(w._host) : N.parent(p);
	}
	return false;
}
for (const prop of Object.getOwnPropertyNames(Element.prototype)) {
	if (prop !== 'role' && !prop.startsWith('aria'))
		continue;
	if (prop.endsWith('Element') || prop.endsWith('Elements')) {
		const attr = '\0els ' + (ELEMENTATTRS[prop] || ELEMENTLISTS[prop]), many = prop.endsWith('s'), last = new WeakMap();
		defineProperty(ElementInternals.prototype, prop, {
			get() {
				const v = N.attr(this._i, attr);
				if (v === null)
					return null;
				const l = v.split(' ').filter((x) => x).map((x) => wrap(+x));
				if (!many)
					return l[0] || null;
				if (!last.has(this))	// (the same array until it is set again)
					last.set(this, Object.freeze(l));
				return last.get(this);
			},
			set(v) {
				last.delete(this);
				if (v === null || v === undefined)
					N.delattr(this._i, attr);
				else
					N.setattr(this._i, attr, (many ? [...v] : [v]).map((e) => {
						if (!(e instanceof Element))
							throw new TypeError(`Failed to set the '${prop}' property on 'ElementInternals': a value is not of type 'Element'.`);
						return idof(e);
					}).join(' '));
			}, enumerable: true, configurable: true});
		continue;
	}
	const attr = '\0' + (prop === 'role' ? prop : 'aria-' + prop.slice(4).toLowerCase());
	defineProperty(ElementInternals.prototype, prop, {
		get() { return N.attr(this._i, attr); },
		set(v) {
			if (v === null || v === undefined)
				N.delattr(this._i, attr);
			else
				N.setattr(this._i, attr, str(v));
		}, enumerable: true, configurable: true});
}

shownin(HTMLElement.prototype, {attachInternals() {
	const i = idof(this), d = ceis(i) !== null ? null : CEDEFS.get(i) || CEMAKING.find((m) => m.el === i)?.def;
	if (!d)
		throw domerr('NotSupportedError', "Failed to execute 'attachInternals' on 'HTMLElement': Unable to attach ElementInternals to non-custom elements.");
	if (d.nointernals)
		throw domerr('NotSupportedError', "Failed to execute 'attachInternals' on 'HTMLElement': ElementInternals is disabled by disabledFeature static field.");
	if (INTERNALS.has(i))
		throw domerr('NotSupportedError', "Failed to execute 'attachInternals' on 'HTMLElement': ElementInternals for the specified element was already attached.");
	const o = new ElementInternals(KEY, i);
	INTERNALS.set(i, o);
	return o;
}});

// the entries a component gives its form
function faceentries(i, name) {
	const v = INTERNALS.get(i)?._value;
	if (v === null || v === undefined)
		return [];
	if (Array.isArray(v))
		return v;
	return name ? [[name, v]] : [];
}
