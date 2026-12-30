// ---- SVG's elements, and the objects their attributes are read as ----

class SVGElement extends Element {
	get className() { return same(this, 'className', () => new SVGAnimatedString(KEY, this, 'class')); }
	get style() { return inlinestyle(idof(this)); }
	set style(v) { this.style.cssText = str(v); }
	get dataset() { return dataset(idof(this)); }
	_shown() {	// whether it is drawn where it is
		if (!this.isConnected || this.closest('clipPath, mask, marker, pattern, defs, symbol, linearGradient, radialGradient, filter') || !smilshown(this))
			return false;
		for (let e = this; e instanceof SVGElement; e = e.parentNode) {
			const p = e.parentNode;
			if (N.computed(idof(e), 'display') === 'none')
				return false;
			if (p instanceof SVGElement && p.localName === 'switch' && [...p.children].find(smilshown) !== e)
				return false;
		}
		return true;
	}
	getBoundingClientRect() {
		if (this instanceof SVGSVGElement && !this.ownerSVGElement || !(this instanceof SVGGraphicsElement) || this.localName === 'foreignObject')
			return super.getBoundingClientRect();
		const b = this._shown() ? N.bbox(idof(this)) : [], m = b.length === 4 ? svgctm(this, true) : null;
		if (!m)
			return new DOMRect(0, 0, 0, 0);
		const xs = [], ys = [];
		for (const [x, y] of [[b[0], b[1]], [b[0] + b[2], b[1]], [b[0], b[1] + b[3]], [b[0] + b[2], b[1] + b[3]]])
			(xs.push(m[0] * x + m[2] * y + m[4]), ys.push(m[1] * x + m[3] * y + m[5]));
		const x = Math.min(...xs), y = Math.min(...ys);
		return new DOMRect(x, y, Math.max(...xs) - x, Math.max(...ys) - y);
	}
	getClientRects() {
		if (this instanceof SVGSVGElement && !this.ownerSVGElement || !(this instanceof SVGGraphicsElement) || this.localName === 'foreignObject')
			return super.getClientRects();
		const a = this._shown() ? [this.getBoundingClientRect()] : [];
		a.item = (k) => a[k] || null;
		return a;
	}
	get ownerSVGElement() {
		for (let p = this.parentNode; p instanceof SVGElement && !(p instanceof SVGCLASSES.SVGForeignObjectElement); p = p.parentNode)
			if (p instanceof SVGSVGElement)
				return p;
		return null;
	}
	get viewportElement() {
		for (let p = this.parentNode; p instanceof SVGElement; p = p.parentNode)
			if (p instanceof SVGSVGElement || N.name(idof(p)) === 'symbol')
				return p;
		return null;
	}
}
for (const k of ['tabIndex', 'autofocus', 'nonce', 'focusGroup', 'focusGroupStart', 'focus', 'blur'])
	defineProperty(SVGElement.prototype, k, Object.getOwnPropertyDescriptor(HTMLElement.prototype, k));
handlerprops(SVGElement.prototype, EVENTNAMES);
for (const C of [HTMLElement, SVGElement])
	defineProperty(C.prototype, 'attributeStyleMap', {get() { return stylemap(this); }, enumerable: true, configurable: true});

// the one object an element's attribute is read as ([SameObject])
const SVGSAME = new WeakMap();
function same(el, prop, make) {
	let m = SVGSAME.get(el);
	if (!m)
		SVGSAME.set(el, m = Object.create(null));
	return m[prop] || (m[prop] = make());
}

// A value an attribute holds (a length, a point of a list) keeps in _own
// what it is part of: _sync() reads the attribute again if it has changed,
// _put() writes it, _ro is set for what a script may not write (animVal).
// One that is part of nothing has none.
const illegal = () => new TypeError('Illegal constructor');
const upd = (o) => { if (o._own) o._own._sync(); return o; };
const wr = (o) => {
	if (o._own) {
		if (o._own._ro)
			throw domerr('NoModificationAllowedError', 'The object is read-only.');
		o._own._sync();
	}
	return o;
};
const chg = (o) => { if (o._own) o._own._put(); };
function flt(v) {	// a float, as Web IDL takes one
	v = Math.fround(+v);
	if (!isFinite(v))
		throw new TypeError('The provided float value is non-finite.');
	return v;
}
function fltstr(v) {	// the shortest decimal that is float v
	if (v === 0)
		return '0';
	for (let p = 6; p < 9; p++) {
		const x = +v.toPrecision(p);
		if (Math.fround(x) === v)
			return String(x);
	}
	return String(+v.toPrecision(9));
}
const MAXFLOAT = Math.fround(3.4028234663852886e38);
const clampf = (v) => isNaN(v) ? 0 : Math.fround(Math.max(-MAXFLOAT, Math.min(MAXFLOAT, v)));
const SVGNUM = '[-+]?(?:\\d*\\.\\d+|\\d+)(?:[eE][-+]?\\d+)?';
const SVGNUMBER = new RegExp(`^\\s*(${SVGNUM})\\s*$`), SVGPAIR = new RegExp(`^\\s*(${SVGNUM})(?:(?:\\s+,?\\s*|,\\s*|(?=[-+]))(${SVGNUM}))?\\s*$`),
	SVGLEN = new RegExp(`^\\s*(${SVGNUM}?)(%|[a-z]*)\\s*$`, 'i');

// el's attribute as it is shown: as its animations have it, if any has
const animtext = (el, a) => {
	const i = idof(el), v = N.computed(i, '\0smil ' + a + ' ' + performance.now() / 1000);
	return v ? v.slice(1) : N.attr(i, a);
};
const parttext = (o) => o._ro ? animtext(o._el, o._attr) : N.attr(idof(o._el), o._attr);
// what an attribute of el is, for the one value it holds
class SVGPart {
	constructor(el, attr, ro, load, text) { (this._el = el, this._attr = attr, this._ro = ro, this._load = load, this._text = text, this._was = undefined); }
	_sync() {
		const t = parttext(this);
		if (t !== this._was)
			(this._was = t, this._load(t));
	}
	_put() { const t = this._text(); this._was = t; setattr(idof(this._el), this._attr, t); }
}

class SVGNumber {
	constructor(...a) { if (a[0] !== KEY) throw illegal(); hidden(this, {_own: null, _v: 0}); }
	get value() { return upd(this)._v; }
	set value(v) { v = flt(v); wr(this)._v = v; chg(this); }
	_set(v) { this._v = v; }
	_get() { return this._v; }
	_text() { return fltstr(this._v); }
}

// a length (SVG 2 §4.3.5): how many of which unit
const SVGUNITS = ['', '', '%', 'em', 'ex', 'px', 'cm', 'mm', 'in', 'pt', 'pc'];
const SVGABS = {'': 1, px: 1, cm: 96 / 2.54, mm: 96 / 25.4, q: 96 / 101.6, in: 96, pt: 4 / 3, pc: 16};
const HORIZONTAL = /^(x|cx|rx|fx|width|x1|x2|dx|startOffset|textLength|markerWidth|refX)$/, VERTICAL = /^(y|cy|ry|fy|height|y1|y2|dy|markerHeight|refY)$/;
class SVGLength {
	constructor(...a) { if (a[0] !== KEY) throw illegal(); hidden(this, {_own: null, _v: 0, _u: '', _c: null}); }
	_parse(s) {	// whether s is one
		const m = SVGLEN.exec(s), u = m ? m[2].toLowerCase() : '';
		if (m && m[1] && (SVGABS[u] || u === '%' || N.computed(1, '\0px 1' + u) !== '')) {
			(this._v = Math.fround(+m[1]), this._u = u, this._c = null);
			return true;
		}
		if (/^\s*var\(\s*--[^]*\)\s*$/i.test(s)) {	// (not one until its style is known: none here)
			(this._v = 0, this._u = '?', this._c = s.trim());
			return true;
		}
		if (!m && /^\s*(calc|min|max|clamp)\(/i.test(s) && CSS.supports('width', s)) {
			(this._v = 0, this._u = '', this._c = s.trim());
			return true;
		}
		return false;
	}
	_set(s) { this._parse(s); }
	_get() { return this._text(); }
	_text() { return this._c !== null ? this._c : fltstr(this._v) + this._u; }
	_el() { const w = this._own; return w ? w._el : null; }
	_per(u) {	// a unit's pixels
		if (SVGABS[u])
			return SVGABS[u];
		const el = this._el();
		if (u === '%') {
			if (!el)
				return 1;
			const [w, h] = svgport(el), a = this._own._attr;
			return (HORIZONTAL.test(a) ? w : VERTICAL.test(a) ? h : Math.sqrt((w * w + h * h) / 2)) / 100;
		}
		return +N.computed(el && el.isConnected ? idof(el) : 1, '\0px 1' + u) || 0;
	}
	get unitType() { upd(this); return this._c !== null ? 0 : this._u === '' ? 1 : Math.max(0, SVGUNITS.indexOf(this._u, 2)); }
	get valueInSpecifiedUnits() { return this._c !== null ? this.value : upd(this)._v; }
	set valueInSpecifiedUnits(v) { v = flt(v); wr(this)._v = v; this._c = null; chg(this); }
	get value() {
		upd(this);
		if (this._c !== null && this._u === '?')
			return 0;
		if (this._c !== null) {
			const el = this._el(), [w, h] = el ? svgport(el) : [100, 100];
			return Math.fround(+N.computed(el && el.isConnected ? idof(el) : 1, '\0px ' + this._c.replace(/([-+]?[\d.]+(?:e[-+]?\d+)?)%/gi, (m, n) => n * (VERTICAL.test(this._own._attr) ? h : w) / 100 + 'px')) || 0);
		}
		return clampf(this._v * this._per(this._u));
	}
	set value(v) {
		v = flt(v);
		wr(this);
		const k = this._per(this._u);
		if (this._c !== null || !k)
			(this._c = null, this._u = '', this._v = v);
		else
			this._v = clampf(v / k);
		chg(this);
	}
	get valueAsString() { return upd(this)._text(); }
	set valueAsString(s) {
		s = str(s);
		wr(this);
		if (s.trim() !== s || !this._parse(s))
			throw domerr('SyntaxError', `The value provided ('${s}') is invalid.`);
		chg(this);
	}
	newValueSpecifiedUnits(u, v) {
		(u = u & 65535, v = flt(v));
		if (!(u >= 1 && u <= 10))
			throw domerr('NotSupportedError', 'Cannot set value with unknown or invalid units (' + u + ').');
		wr(this);
		(this._c = null, this._v = v, this._u = SVGUNITS[u]);
		chg(this);
	}
	convertToSpecifiedUnits(u) {
		u = u & 65535;
		if (!(u >= 1 && u <= 10))
			throw domerr('NotSupportedError', 'Cannot convert to unknown or invalid units (' + u + ').');
		wr(this);
		if (this._c !== null && this._u === '?')
			throw domerr('NotSupportedError', 'The length cannot be converted.');
		const px = this._c !== null ? this.value : this._v * this._per(this._u), k = this._per(SVGUNITS[u]);
		if (!k)
			throw domerr('NotSupportedError', 'The length cannot be converted.');
		(this._c = null, this._v = clampf(+(px / k).toPrecision(12)), this._u = SVGUNITS[u]);
		chg(this);
	}
}

class SVGAngle {
	constructor(...a) { if (a[0] !== KEY) throw illegal(); hidden(this, {_own: null, _v: 0, _u: ''}); }
	_parse(s) {
		const m = SVGLEN.exec(s), u = m ? m[2].toLowerCase() : '';
		if (!m || !m[1] || !SVGDEG[u])
			return false;
		(this._v = clampf(+m[1]), this._u = u);
		return true;
	}
	_text() { return fltstr(this._v) + this._u; }
	get unitType() { return Math.max(0, SVGANGLES.indexOf(upd(this)._u, 1)); }
	get value() { return upd(this), clampf(this._v * SVGDEG[this._u]); }
	set value(v) { v = flt(v); wr(this); this._v = clampf(v / SVGDEG[this._u]); chg(this); }
	get valueInSpecifiedUnits() { return upd(this)._v; }
	set valueInSpecifiedUnits(v) { v = flt(v); wr(this)._v = v; chg(this); }
	get valueAsString() { return upd(this)._text(); }
	set valueAsString(s) {
		s = str(s);
		wr(this);
		if (s.trim() !== s || !this._parse(s))
			throw domerr('SyntaxError', `The value provided ('${s}') is invalid.`);
		chg(this);
	}
	newValueSpecifiedUnits(u, v) {
		(u = u & 65535, v = flt(v));
		if (!(u >= 1 && u <= 4))
			throw domerr('NotSupportedError', 'Cannot set value with unknown or invalid units (' + u + ').');
		wr(this);
		(this._v = v, this._u = SVGANGLES[u]);
		chg(this);
	}
	convertToSpecifiedUnits(u) {
		u = u & 65535;
		if (!(u >= 1 && u <= 4))
			throw domerr('NotSupportedError', 'Cannot convert to unknown or invalid units (' + u + ').');
		wr(this);
		const d = clampf(this._v * SVGDEG[this._u]);
		(this._v = clampf(d / SVGDEG[SVGANGLES[u]]), this._u = SVGANGLES[u]);
		chg(this);
	}
}
const SVGANGLES = ['', '', 'deg', 'rad', 'grad'], SVGDEG = {'': 1, deg: 1, rad: 180 / Math.PI, grad: 0.9, turn: 360};

class SVGPoint {
	constructor(...a) { if (a[0] !== KEY) throw illegal(); hidden(this, {_own: null, _x: a[1] || 0, _y: a[2] || 0}); }
	get x() { return upd(this)._x; }
	set x(v) { v = flt(v); wr(this)._x = v; chg(this); }
	get y() { return upd(this)._y; }
	set y(v) { v = flt(v); wr(this)._y = v; chg(this); }
	_set(v) { [this._x, this._y] = v; }
	_get() { return [this._x, this._y]; }
	_text() { return fltstr(this._x) + ' ' + fltstr(this._y); }
	matrixTransform(m = {}) {
		upd(this);
		const [a, b, c, d, e, f] = mx2(m);
		return new SVGPoint(KEY, a * this._x + c * this._y + e, b * this._x + d * this._y + f);
	}
}
class SVGRect {
	constructor(...a) { if (a[0] !== KEY) throw illegal(); hidden(this, {_own: null, _r: [a[1] || 0, a[2] || 0, a[3] || 0, a[4] || 0]}); }
}
['x', 'y', 'width', 'height'].forEach((k, i) => defineProperty(SVGRect.prototype, k, {
	get() { return upd(this)._r[i]; }, set(v) { v = flt(v); wr(this)._r[i] = v; chg(this); }, enumerable: true, configurable: true}));

// a DOMMatrix2DInit's six numbers (Geometry 1, "validate and fixup")
function mx2(m) {
	if (m instanceof SVGMatrix)
		return upd(m)._m;
	if (m === null || m === undefined)
		m = {};
	if (typeof m !== 'object' && typeof m !== 'function')
		throw new TypeError("The provided value is not of type 'DOMMatrix2DInit'.");
	return [['a', 'm11', 1], ['b', 'm12', 0], ['c', 'm21', 0], ['d', 'm22', 1], ['e', 'm41', 0], ['f', 'm42', 0]].map(([k, l, dflt]) => {
		const x = m[k], y = m[l];
		if (x !== undefined && y !== undefined && +x !== +y && !(isNaN(x) && isNaN(y)))
			throw new TypeError(`The '${l}' property should equal the '${k}' property.`);
		return x !== undefined ? +x : y !== undefined ? +y : dflt;
	});
}
class SVGMatrix {
	constructor(...a) { if (a[0] !== KEY) throw illegal(); hidden(this, {_own: null, _m: a[1] || [1, 0, 0, 1, 0, 0]}); }
	multiply(o = {}) { return new SVGMatrix(KEY, cmul(upd(this)._m, mx2(o))); }
	inverse() {
		const i = cinv(upd(this)._m);
		if (!i)
			throw domerr('InvalidStateError', 'The matrix is not invertible.');
		return new SVGMatrix(KEY, i);
	}
	translate(x, y) { return this.multiply({e: flt(x), f: flt(y)}); }
	scale(s) { s = flt(s); return this.multiply({a: s, d: s}); }
	scaleNonUniform(x, y) { return this.multiply({a: flt(x), d: flt(y)}); }
	rotate(a) { a = flt(a) * Math.PI / 180; const c = Math.cos(a), s = Math.sin(a); return this.multiply({a: c, b: s, c: -s, d: c}); }
	rotateFromVector(x, y) {
		(x = flt(x), y = flt(y));
		if (x === 0 || y === 0)
			throw domerr('InvalidAccessError', 'Arguments cannot be zero.');
		return this.rotate(Math.atan2(y, x) * 180 / Math.PI);
	}
	flipX() { return this.multiply({a: -1}); }
	flipY() { return this.multiply({d: -1}); }
	skewX(a) { return this.multiply({c: Math.tan(flt(a) * Math.PI / 180)}); }
	skewY(a) { return this.multiply({b: Math.tan(flt(a) * Math.PI / 180)}); }
}
['a', 'b', 'c', 'd', 'e', 'f'].forEach((k, i) => defineProperty(SVGMatrix.prototype, k, {
	get() { return upd(this)._m[i]; },
	set(v) {
		v = +v;
		if (!isFinite(v))
			throw new TypeError(`Failed to set the '${k}' property on 'SVGMatrix': The provided double value is non-finite.`);
		wr(this);
		(this._m = this._m.slice())[i] = v;
		chg(this);
	}, enumerable: true, configurable: true}));

// one function of a transform attribute (SVG 2 §8.8)
class SVGTransform {
	constructor(...a) { if (a[0] !== KEY) throw illegal(); hidden(this, {_own: null, _t: 1, _a: 0, _s: null, _x: null, _m: [1, 0, 0, 1, 0, 0]}); }
	get type() { return upd(this)._t; }
	get angle() { return upd(this)._a; }
	get matrix() {
		upd(this);
		if (!this._x) {
			const x = this._x = new SVGMatrix(KEY), t = this;
			x._own = {
				get _ro() { return !!t._own && t._own._ro; },
				_sync() { upd(t); x._m = t._m; },
				_put() { (t._t = 1, t._a = 0, t._s = null, t._m = x._m); chg(t); },
			};
		}
		return this._x;
	}
	_is(t, m, a, s) { (this._t = t, this._m = m, this._a = a, this._s = s); }
	_to(...a) { wr(this)._is(...a); chg(this); }
	setMatrix(m = {}) { this._to(1, mx2(m).slice(), 0, null); }
	setTranslate(x, y) { (x = flt(x), y = flt(y)); this._to(2, [1, 0, 0, 1, x, y], 0, `translate(${fltstr(x)} ${fltstr(y)})`); }
	setScale(x, y) { (x = flt(x), y = flt(y)); this._to(3, [x, 0, 0, y, 0, 0], 0, `scale(${fltstr(x)} ${fltstr(y)})`); }
	setRotate(a, x, y) { (a = flt(a), x = flt(x), y = flt(y)); this._to(4, turnabout(a, x, y), a, x || y ? `rotate(${fltstr(a)} ${fltstr(x)} ${fltstr(y)})` : `rotate(${fltstr(a)})`); }
	setSkewX(a) { a = flt(a); this._to(5, [1, 0, Math.tan(a * Math.PI / 180), 1, 0, 0], a, `skewX(${fltstr(a)})`); }
	setSkewY(a) { a = flt(a); this._to(6, [1, Math.tan(a * Math.PI / 180), 0, 1, 0, 0], a, `skewY(${fltstr(a)})`); }
	_set(v) { this._is(...v); }
	_get() { return [this._t, this._m, this._a, this._s]; }
	_text() { return this._s || `matrix(${this._m.map((x) => fltstr(Math.fround(x))).join(' ')})`; }
}
function turnabout(a, x, y) {
	const c = Math.cos(a * Math.PI / 180), s = Math.sin(a * Math.PI / 180);
	return [c, s, -s, c, x - c * x + s * y, y - s * x - c * y];
}
// a transform attribute's functions, each as SVGTransform._set takes it; none
// if it is not a list of them
function svgtransforms(s) {
	const r = [], re = /\s*(?:,\s*)?(matrix|translate|scale|rotate|skewX|skewY)\s*\(([^)]*)\)/y;
	s = s.trim();
	let at = 0;
	for (let m; at < s.length && (re.lastIndex = at, m = re.exec(s)) !== null; at = re.lastIndex) {
		const v = svgnumbers(m[2]), n = v ? v.length : 0, t = new SVGTransform(KEY);
		if (m[1] === 'matrix' && n === 6) t.setMatrix({a: v[0], b: v[1], c: v[2], d: v[3], e: v[4], f: v[5]});
		else if (m[1] === 'translate' && (n === 1 || n === 2)) t.setTranslate(v[0], v[1] || 0);
		else if (m[1] === 'scale' && (n === 1 || n === 2)) t.setScale(v[0], n === 1 ? v[0] : v[1]);
		else if (m[1] === 'rotate' && (n === 1 || n === 3)) t.setRotate(v[0], v[1] || 0, v[2] || 0);
		else if (m[1] === 'skewX' && n === 1) t.setSkewX(v[0]);
		else if (m[1] === 'skewY' && n === 1) t.setSkewY(v[0]);
		else return [];
		r.push(t._get());
	}
	return at < s.length ? [] : r;
}
// a list of numbers with blanks or a comma between; null if it is none
function svgnumbers(s) {
	const r = [], re = new RegExp(`\\s*(${SVGNUM})\\s*(,?)`, 'y');
	let at = 0, comma = false;
	for (let m; (re.lastIndex = at, m = re.exec(s)) !== null; at = re.lastIndex)
		(r.push(+m[1]), comma = m[2] !== '');
	return !comma && !s.slice(at).trim() ? r : null;
}

// ---- lists (SVG 2 §4.3.10) ----

const SVGLISTED = {
	get(t, k, r) { const n = indexed(k); return n >= 0 ? (t._sync(), t._l[n]) : Reflect.get(t, k, r); },
	set(t, k, v, r) {
		const n = indexed(k);
		if (n < 0)
			return Reflect.set(t, k, v);
		if (n === r.length)
			r.appendItem(v);
		else
			r.replaceItem(v, n);
		return true;
	},
	has(t, k) { const n = indexed(k); return n >= 0 ? (t._sync(), n < t._l.length) : k in t; },
	ownKeys(t) { t._sync(); return [...t._l.keys()].map(String).concat(Reflect.ownKeys(t)); },
	getOwnPropertyDescriptor(t, k) {
		const n = indexed(k);
		if (n < 0)
			return Reflect.getOwnPropertyDescriptor(t, k);
		t._sync();
		return n < t._l.length ? {value: t._l[n], writable: true, enumerable: true, configurable: true} : undefined;
	},
	deleteProperty(t, k) { return indexed(k) < 0 && Reflect.deleteProperty(t, k); },
};
// a list's class: of Item, or of strings; parse gives an attribute's values
function svglist(Item, parse, sep = ' ') {
	return class {
		constructor(...a) {
			if (a[0] !== KEY)
				throw illegal();
			hidden(this, {_el: a[1], _attr: a[2], _ro: !!a[3], _was: undefined, _l: []});
			return new Proxy(this, SVGLISTED);
		}
		_sync() {
			const t = parttext(this);
			if (t === this._was)
				return;
			this._was = t;
			const v = t === null ? [] : parse(t), l = this._l;
			if (!Item) {
				this._l = v;
				return;
			}
			while (l.length > v.length)
				l.pop()._own = null;
			for (let k = 0; k < v.length; k++) {
				if (k >= l.length)
					(l.push(new Item(KEY)), l[k]._own = this);
				l[k]._set(v[k]);
			}
		}
		_put() {
			const t = this._l.map((x) => Item ? x._text() : x).join(sep);
			this._was = t;
			setattr(idof(this._el), this._attr, t);
		}
		_take(v) {	// v as an element to be: one that is another list's already is copied
			if (!Item)
				return str(v);
			if (!(v instanceof Item))
				throw new TypeError(`The provided value is not of type '${Item.name}'.`);
			if (v._own) {
				const c = new Item(KEY);
				c._set(upd(v)._get());
				v = c;
			}
			return v;
		}
		_at(k) {
			if (k >= this._l.length)
				throw domerr('IndexSizeError', `The index provided (${k}) is greater than or equal to the maximum bound (${this._l.length}).`);
			return k;
		}
		_splice(k, n, ...v) {
			for (const x of v)
				if (Item)
					x._own = this;
			for (const x of this._l.splice(k, n, ...v))
				if (Item)
					x._own = null;
			this._put();
		}
		get length() { this._sync(); return this._l.length; }
		get numberOfItems() { this._sync(); return this._l.length; }
		clear() { svgrw(this); this._splice(0, this._l.length); }
		initialize(v) { v = this._take(v); svgrw(this); this._splice(0, this._l.length, v); return v; }
		getItem(k) { k >>>= 0; this._sync(); return this._l[this._at(k)]; }
		insertItemBefore(v, k) { (v = this._take(v), k >>>= 0); svgrw(this); this._splice(Math.min(k, this._l.length), 0, v); return v; }
		replaceItem(v, k) { (v = this._take(v), k >>>= 0); svgrw(this); this._splice(this._at(k), 1, v); return v; }
		removeItem(k) { k >>>= 0; svgrw(this); const v = this._l[this._at(k)]; this._splice(k, 1); return v; }
		appendItem(v) { v = this._take(v); svgrw(this); this._splice(this._l.length, 0, v); return v; }
	};
}
function svgrw(l) {
	if (l._ro)
		throw domerr('NoModificationAllowedError', 'The object is read-only.');
	l._sync();
}
const SVGNumberList = svglist(SVGNumber, (s) => (svgnumbers(s) || []).map(Math.fround));
const SVGLengthList = svglist(SVGLength, (s) => {
	const l = s.trim() ? s.trim().split(/\s*,\s*|\s+/) : [], t = new SVGLength(KEY);
	return l.every((x) => t._parse(x)) ? l : [];
});
const SVGPointList = svglist(SVGPoint, (s) => {
	const v = svgnumbers(s) || [], r = [];	// (one coordinate over is dropped)
	for (let k = 0; k + 1 < v.length; k += 2)
		r.push([Math.fround(v[k]), Math.fround(v[k + 1])]);
	return r;
});
const SVGStringList = svglist(null, (s) => s.split(/\s+/).filter((x) => x));
const SVGCommaList = svglist(null, (s) => s.split(',').map((x) => x.trim()), ', ');
const SVGTransformList = svglist(SVGTransform, svgtransforms);
hidden(SVGTransformList.prototype, {
	createSVGTransformFromMatrix(m = {}) { const t = new SVGTransform(KEY); t.setMatrix(m); return t; },
	consolidate() {
		svgrw(this);
		if (!this._l.length)
			return null;
		const t = this.createSVGTransformFromMatrix(new SVGMatrix(KEY, this._l.map((x) => x._m).reduce(cmul)));
		this._splice(0, this._l.length, t);
		return t;
	},
});

const ALIGNS = ['', 'none'];
for (const y of ['YMin', 'YMid', 'YMax'])
	ALIGNS.push('xMin' + y, 'xMid' + y, 'xMax' + y);
class SVGPreserveAspectRatio {
	constructor(...a) { if (a[0] !== KEY) throw illegal(); hidden(this, {_own: null, _a: 6, _s: 1}); }
	_set(s) {
		const m = /^\s*(?:defer\s+)?(none|x(?:Min|Mid|Max)Y(?:Min|Mid|Max))(?:\s+(meet|slice))?\s*$/.exec(s || '');
		(this._a = m ? ALIGNS.indexOf(m[1]) : 6, this._s = m && m[2] === 'slice' ? 2 : 1);
	}
	_text() { return ALIGNS[this._a] + (this._a === 1 ? '' : this._s === 2 ? ' slice' : ' meet'); }
	get align() { return upd(this)._a; }
	set align(v) { v &= 65535; wr(this); if (!(v >= 1 && v <= 10)) throw new TypeError('The alignment provided is invalid.'); this._a = v; chg(this); }
	get meetOrSlice() { return upd(this)._s; }
	set meetOrSlice(v) { v &= 65535; wr(this); if (!(v >= 1 && v <= 2)) throw new TypeError('The meetOrSlice provided is invalid.'); this._s = v; chg(this); }
}

// ---- animated ones: a base value, and what is shown (the same here) ----

const animated = () => class {	// of an object each
	constructor(...a) { if (a[0] !== KEY) throw illegal(); hidden(this, {_b: a[1], _v: a[2]}); }
	get baseVal() { return this._b; }
	get animVal() { return this._v; }
};
const animatedas = (conv) => class {	// of a number or a string: get and put are an attribute's
	constructor(...a) { if (a[0] !== KEY) throw illegal(); hidden(this, {_el: a[1], _attr: a[2], _g: a[3] || ((v) => v || ''), _p: a[4] || str}); }
	get baseVal() { return this._g(N.attr(idof(this._el), this._attr), this._el); }
	set baseVal(v) { v = this._p(conv(v), this._el); setattr(idof(this._el), this._attr, v); }
	get animVal() { return this._g(animtext(this._el, this._attr), this._el); }
};
const SVGAnimatedAngle = animated(), SVGAnimatedLength = animated(), SVGAnimatedLengthList = animated(), SVGAnimatedNumberList = animated(),
	SVGAnimatedPreserveAspectRatio = animated(), SVGAnimatedRect = animated(), SVGAnimatedTransformList = animated();
const SVGAnimatedBoolean = animatedas(Boolean), SVGAnimatedEnumeration = animatedas((v) => +v & 65535), SVGAnimatedInteger = animatedas((v) => v | 0),
	SVGAnimatedNumber = animatedas(flt);
class SVGAnimatedString {
	constructor(...a) { if (a[0] !== KEY) throw illegal(); hidden(this, {_el: a[1], _attr: a[2]}); }
	_name() {	// (href, or the xlink:href there is and no other)
		const i = idof(this._el);
		return this._attr === 'href' && N.attr(i, 'href') === null && N.attr(i, 'xlink:href') !== null ? 'xlink:href' : this._attr;
	}
	get baseVal() { return N.attr(idof(this._el), this._name()) || ''; }
	set baseVal(v) { const i = idof(this._el); setattr(i, this._name(), this._attr === 'href' ? ttattr(i, 'href', null, v) : str(v)); }
	get animVal() { return animtext(this._el, this._name()) || ''; }
}

const NOTLESS = /^(width|height|r|rx|ry|fr|markerWidth|markerHeight|textLength)$/;	// lengths that are never less than none
// the part or list made twice: the one written, the one read alone
const twice = (A, make) => new A(KEY, make(false), make(true));
function svgpart(C, el, attr, ro, dflt, load, text) {
	const v = new C(KEY);
	v._own = new SVGPart(el, attr, ro, load || ((s) => { if (s === null || !v._parse(s) || v._v < 0 && v._c === null && NOTLESS.test(attr)) v._parse(dflt); }), text || (() => v._text()));
	return v;
}
// what each kind of member is: el, its attribute, what the table says of it
const SVGKINDS = {
	L: (el, a, d) => twice(SVGAnimatedLength, (ro) => svgpart(SVGLength, el, a, ro, d || '0')),
	S: (el, a) => new SVGAnimatedString(KEY, el, a),
	B: (el, a) => new SVGAnimatedBoolean(KEY, el, a, (s) => s === 'true', String),
	N: (el, a, d) => new SVGAnimatedNumber(KEY, el, a, (s) => { const m = SVGNUMBER.exec(s || ''); return m ? Math.fround(+m[1]) : +d || 0; }, fltstr),
	O: (el, a) => new SVGAnimatedNumber(KEY, el, a, (s) => { const m = SVGLEN.exec(s || ''); return m && m[1] && (m[2] === '' || m[2] === '%') ? Math.fround(m[2] ? m[1] / 100 : +m[1]) : 0; }, fltstr),
	I: (el, a, d) => new SVGAnimatedInteger(KEY, el, a, (s) => /^\s*[-+]?\d+\s*$/.test(s || '') ? +s : +d || 0, String),
	// the first and the second number of an attribute that has one or two
	1: (el, a, d) => svgtwo(el, a, d, 0),
	2: (el, a, d) => svgtwo(el, a, d, 1),
	n: (el, a) => twice(SVGAnimatedNumberList, (ro) => new SVGNumberList(KEY, el, a, ro)),
	l: (el, a) => twice(SVGAnimatedLengthList, (ro) => new SVGLengthList(KEY, el, a, ro)),
	T: (el, a) => twice(SVGAnimatedTransformList, (ro) => new SVGTransformList(KEY, el, a, ro)),
	p: (el, a) => new SVGPointList(KEY, el, 'points', a !== 'points'),
	P: (el, a) => twice(SVGAnimatedPreserveAspectRatio, (ro) => {
		const v = svgpart(SVGPreserveAspectRatio, el, a, ro, '', (s) => v._set(s));
		return v;
	}),
	V: (el, a) => twice(SVGAnimatedRect, (ro) => {
		const v = svgpart(SVGRect, el, a, ro, '', (s) => { const n = svgnumbers(s || ''); v._r = n && n.length === 4 && n[2] >= 0 && n[3] >= 0 ? n.map(Math.fround) : [0, 0, 0, 0]; }, () => v._r.map(fltstr).join(' '));
		return v;
	}),
	A: (el) => twice(SVGAnimatedAngle, (ro) => svgpart(SVGAngle, el, 'orient', ro, '0')),
	s: (el, a) => new SVGStringList(KEY, el, a),
	c: (el, a) => new SVGCommaList(KEY, el, a),
	// an enumeration: its words, the one it is without first
	E: (el, a, d) => {
		const [w0, ...l] = d.split(',');
		return new SVGAnimatedEnumeration(KEY, el, a, (s) => (l.indexOf(s === null ? w0 : s) + 1) || l.indexOf(w0) + 1, (n) => {
			if (!(n >= 1 && n <= l.length))
				throw new TypeError('The enumeration value provided (' + n + ') is ' + (n ? 'larger than the largest allowed value.' : '0, which is not settable.'));
			return l[n - 1];
		});
	},
	o: (el) => new SVGAnimatedEnumeration(KEY, el, 'orient', (s) => s === 'auto' ? 1 : s === 'auto-start-reverse' ? 3 : 2, (n) => {
		if (!(n >= 1 && n <= 3))
			throw new TypeError('The enumeration value provided is out of range.');
		return ['auto', el.orientAngle.baseVal.valueAsString, 'auto-start-reverse'][n - 1];
	}),
};
function svgtwo(el, a, d, k) {
	const C = d === '3' || a === 'order' ? SVGAnimatedInteger : SVGAnimatedNumber;
	const get = (s) => {
		const m = SVGPAIR.exec(s || '');
		return m ? [+m[1], +(m[2] === undefined ? m[1] : m[2])] : [+d || 0, +d || 0];
	};
	return new C(KEY, el, a, (s) => { const v = get(s)[k]; return C === SVGAnimatedInteger ? v | 0 : Math.fround(v); }, (v) => {
		const p = get(N.attr(idof(el), a));
		p[k] = v;
		return p.map((x) => fltstr(Math.fround(x))).join(', ');
	});
}
// C's members, "property=attribute:kind default" each (the attribute left
// out where it has the property's name)
const SVGMEMBERS = new Map();	// a class: how many it has (they refuse what is none of its already: svgidl)
function svgmembers(C, l) {
	const P = C.prototype;
	let k0 = SVGMEMBERS.get(C) || 0;
	for (const w of l.trim().split(/\s+/)) {
		const [, prop, attr, k, d] = /^(\w+)(?:=([\w:-]+))?:(\w)(.*)$/.exec(w), make = SVGKINDS[k];
		defineProperty(P, prop, Object.getOwnPropertyDescriptor({get [prop]() {
			if (this === P || !(this instanceof C))
				throw new TypeError('Illegal invocation');
			return same(this, prop, () => make(this, attr || prop, d));
		}}, prop));
		k0++;
	}
	SVGMEMBERS.set(C, k0);
}
// constants, on the interface and its prototype: numbered from 0, the unknown
function svgconsts(C, pre, words) {
	('unknown,' + words).split(',').forEach((w, k) => {
		for (const o of [C, C.prototype])
			defineProperty(o, pre + w.toUpperCase().replace(/-/g, '_'), {value: k, enumerable: true, writable: false, configurable: false});
	});
}

// ---- the elements ----

const SVGBOTH = 'userSpaceOnUse,objectBoundingBox';
class SVGUnitTypes { constructor() { throw illegal(); } }
svgconsts(SVGUnitTypes, 'SVG_UNIT_TYPE_', 'userSpaceOnUse,objectBoundingBox');
svgconsts(SVGLength, 'SVG_LENGTHTYPE_', 'number,percentage,ems,exs,px,cm,mm,in,pt,pc');
svgconsts(SVGAngle, 'SVG_ANGLETYPE_', 'unspecified,deg,rad,grad');
svgconsts(SVGTransform, 'SVG_TRANSFORM_', 'matrix,translate,scale,rotate,skewX,skewY');
svgconsts(SVGPreserveAspectRatio, 'SVG_PRESERVEASPECTRATIO_', ALIGNS.slice(1).join());
svgconsts(SVGPreserveAspectRatio, 'SVG_MEETORSLICE_', 'meet,slice');

const BOX = 'x:L y:L width:L height:L', PRIMITIVE = 'x:L0% y:L0% width:L100% height:L100% result:S', FIT = 'viewBox:V preserveAspectRatio:P';
const TESTS = 'requiredExtensions:s systemLanguage:c';

class SVGGraphicsElement extends SVGElement {
	getBBox(opts = {}) {
		const b = N.bbox(idof(this));
		return b.length === 4 ? new SVGRect(KEY, ...b.map(Math.fround)) : new SVGRect(KEY);
	}
	getCTM() { const m = svgctm(this, false) || !connected(idof(this)) && [1, 0, 0, 1, 0, 0]; return m && new SVGMatrix(KEY, m); }
	getScreenCTM() { const m = svgctm(this, true) || !connected(idof(this)) && [1, 0, 0, 1, 0, 0]; return m && new SVGMatrix(KEY, m); }
}
svgmembers(SVGGraphicsElement, 'transform:T ' + TESTS);

// the size percentages of el's lengths are of
function svgport(el) {
	const v = el.ownerSVGElement || (el instanceof SVGSVGElement ? null : el.viewportElement);
	if (!v) {
		if (!(el instanceof SVGSVGElement) || !el.isConnected)
			return [100, 100];
		const p = el.parentElement, r = p ? p.getBoundingClientRect() : null;
		return r ? [r.width, r.height] : N.viewport();
	}
	const b = v.viewBox.baseVal;
	return b.width && b.height ? [b.width, b.height] : svgsize(v);
}
function svgsize(v) {
	if (!v.ownerSVGElement) {
		const c = v.isConnected ? computedstyle(idof(v)) : null, w = c ? parseFloat(c.width) : NaN, h = c ? parseFloat(c.height) : NaN;
		if (!isNaN(w) && !isNaN(h))
			return [w, h];
	}
	return [v.width.baseVal.value, v.height.baseVal.value];
}
// from v's view box to v's own box (SVG 2 §8.2)
function svgview(v) {
	const b = v.viewBox.baseVal;
	if (!b.width || !b.height)
		return [1, 0, 0, 1, 0, 0];
	const [w, h] = svgsize(v), p = v.preserveAspectRatio.baseVal, a = p.align;
	let sx = w / b.width, sy = h / b.height;
	if (a === 1)
		return [sx, 0, 0, sy, -b.x * sx, -b.y * sy];
	sx = sy = p.meetOrSlice === 2 ? Math.max(sx, sy) : Math.min(sx, sy);
	return [sx, 0, 0, sy, -b.x * sx + (w - b.width * sx) * ((a - 2) % 3) / 2, -b.y * sy + (h - b.height * sy) * Math.floor((a - 2) / 3) / 2];
}
// what el's own transform is, as drawn
function svgown(el) {
	const t = el.isConnected ? computedstyle(idof(el)).transform : 'none';
	if (t && t !== 'none') {
		const m = new DOMMatrix(t);
		return [m.a, m.b, m.c, m.d, m.e, m.f];
	}
	return el.transform ? el.transform.baseVal._l.map((x) => x._m).reduce(cmul, [1, 0, 0, 1, 0, 0]) : [1, 0, 0, 1, 0, 0];
}
function svgctm(el, screen) {
	if (screen && !el.isConnected)
		return null;
	let m = [1, 0, 0, 1, 0, 0];
	for (let e = el; e instanceof SVGElement; e = e.parentNode) {
		if (e instanceof SVGSVGElement) {
			m = cmul(svgview(e), m);
			if (e.parentNode instanceof SVGElement)
				m = cmul([1, 0, 0, 1, e.x.baseVal.value, e.y.baseVal.value], m);
			else if (screen) {
				const c = computedstyle(idof(e)), r = e.getBoundingClientRect(), w = N.computed(idof(e), '\0ctm'), px = (k) => parseFloat(c[k]) || 0;
				if (w)
					m = cmul(cmul(w.split(' ').map(Number), [1, 0, 0, 1, px('borderLeftWidth') + px('paddingLeft'), px('borderTopWidth') + px('paddingTop')]), m);
				else
					m = cmul([1, 0, 0, 1, r.left + px('borderLeftWidth') + px('paddingLeft'), r.top + px('borderTopWidth') + px('paddingTop')], m);
			}
			if (!screen)
				return m;
		} else {
			if (e.transform)
				e.transform.baseVal.length;	// (read afresh)
			m = cmul(svgown(e), m);
		}
	}
	return screen || el.ownerSVGElement ? m : null;
}

class SVGGeometryElement extends SVGGraphicsElement {
	_path() {	// its outline
		const p = new CPath(), i = idof(this), v = (k) => {
			const t = this.isConnected ? computedstyle(i)[k] : '', c = /px$/.test(t) ? parseFloat(t) : NaN;
			return isNaN(c) ? this[k].baseVal.value : c;
		};
		switch (N.name(i)) {
		case 'path': {
			const c = this.isConnected ? /^path\((?:\w+,\s*)?(["'])(.*?)\1/.exec(computedstyle(i).d || '') : null;
			const m = c || /(?:^|;)\s*d\s*:\s*path\(\s*(["'])(.*?)\1/.exec(N.attr(i, 'style') || '');
			svgpath(p, m ? m[2] : N.attr(i, 'd') || '');
			break;
		}
		case 'line':
			p.move(this.x1.baseVal.value, this.y1.baseVal.value);
			p.line(this.x2.baseVal.value, this.y2.baseVal.value);
			break;
		case 'polyline': case 'polygon': {
			const l = this.points;
			for (let k = 0; k < l.length; k++)
				k ? p.line(l[k].x, l[k].y) : p.move(l[0].x, l[0].y);
			if (N.name(i) === 'polygon')
				p.close();
			break;
		}
		case 'rect': {
			const [x, y, w, h] = ['x', 'y', 'width', 'height'].map(v);
			if (!(w > 0 && h > 0))
				break;
			let rx = v('rx'), ry = v('ry');
			const has = (k) => this.isConnected ? !/^(auto|)$/.test(computedstyle(i)[k] || '') || N.attr(i, k) !== null : N.attr(i, k) !== null;
			if (!has('rx')) rx = has('ry') ? ry : 0;
			else if (!has('ry')) ry = rx;
			(rx = Math.min(rx, w / 2), ry = Math.min(ry, h / 2));
			if (rx > 0 && ry > 0)
				svgpath(p, `M${x + rx} ${y}H${x + w - rx}A${rx} ${ry} 0 0 1 ${x + w} ${y + ry}V${y + h - ry}A${rx} ${ry} 0 0 1 ${x + w - rx} ${y + h}H${x + rx}A${rx} ${ry} 0 0 1 ${x} ${y + h - ry}V${y + ry}A${rx} ${ry} 0 0 1 ${x + rx} ${y}z`);
			else
				svgpath(p, `M${x} ${y}h${w}v${h}h${-w}z`);
			break;
		}
		default: {
			const x = v('cx'), y = v('cy'), e = N.name(i) === 'ellipse';
			let a = v(e ? 'rx' : 'r'), b = e ? v('ry') : a;
			const auto = (k) => this.isConnected ? /^(auto|)$/.test(computedstyle(i)[k] || '') : N.attr(i, k) === null || N.attr(i, k) === 'auto';
			if (e && auto('rx') && auto('ry')) a = b = 0;
			else if (e && auto('rx')) a = b;
			else if (e && auto('ry')) b = a;
			if (a > 0 && b > 0)
				svgpath(p, `M${x + a} ${y}A${a} ${b} 0 0 1 ${x} ${y + b}A${a} ${b} 0 0 1 ${x - a} ${y}A${a} ${b} 0 0 1 ${x} ${y - b}A${a} ${b} 0 0 1 ${x + a} ${y}z`);
		}
		}
		return p;
	}
	_lines() { return this._path().lines().map((c) => c.closed ? [...c, c[0]] : c).filter((c) => c.length > 1); }
	getTotalLength() {
		let t = 0;
		for (const c of this._lines())
			for (let k = 1; k < c.length; k++)
				t += Math.hypot(c[k][0] - c[k - 1][0], c[k][1] - c[k - 1][1]);
		return Math.fround(t);
	}
	getPointAtLength(s) {
		s = Math.max(0, flt(s));
		const p = this._path().lines();
		if (!p.length || !p[0].length)
			throw domerr('InvalidStateError', "The element's path is empty.");
		let last = p[0][0];
		for (const c of this._lines())
			for (let k = 1; k < c.length; k++) {
				const [ax, ay] = c[k - 1], [bx, by] = last = c[k], w = Math.hypot(bx - ax, by - ay);
				if (w > 0 && s <= w)
					return new SVGPoint(KEY, Math.fround(ax + (bx - ax) * s / w), Math.fround(ay + (by - ay) * s / w));
				s -= w;
			}
		return new SVGPoint(KEY, last[0], last[1]);
	}
	isPointInFill(pt = {}) {
		const x = +(pt?.x ?? 0), y = +(pt?.y ?? 0);
		if (!isFinite(x) || !isFinite(y))
			return false;
		const p = this._path();	// (its edge is in it)
		return p.has(x, y, this.isConnected ? computedstyle(idof(this)).fillRule || 'nonzero' : N.attr(idof(this), 'fill-rule') || 'nonzero') || p.near(x, y, 1e-2);
	}
	isPointInStroke(pt = {}) {
		let x = +(pt?.x ?? 0), y = +(pt?.y ?? 0);
		if (!isFinite(x) || !isFinite(y))
			return false;
		const i = idof(this), c = this.isConnected ? computedstyle(i) : null, prop = (p, or) => c ? c.getPropertyValue(p) || or : N.attr(i, p) || or;
		const w = parseFloat(prop('stroke-width', '1')), hw = (isNaN(w) ? 1 : w) / 2, cap = prop('stroke-linecap', 'butt'), join = prop('stroke-linejoin', 'miter'), limit = parseFloat(prop('stroke-miterlimit', '4'));
		let lines = this._lines().map((l) => l.filter((q, k) => !k || q[0] !== l[k - 1][0] || q[1] !== l[k - 1][1]));
		const shut = (l) => l.length > 2 && l[0][0] === l[l.length - 1][0] && l[0][1] === l[l.length - 1][1];
		let dash = prop('stroke-dasharray', 'none').split(/[\s,]+/).map(parseFloat).filter((v) => v === v);
		if (dash.length && dash.every((v) => v >= 0) && dash.some((v) => v > 0)) {
			if (dash.length & 1)
				dash = dash.concat(dash);
			let k = 1;
			if (N.attr(i, 'pathLength') !== null && this.pathLength.baseVal > 0)
				k = this.getTotalLength() / this.pathLength.baseVal;
			dash = dash.map((v) => v * k);
			const all = dash.reduce((a, b) => a + b), off = (((parseFloat(prop('stroke-dashoffset', '0')) || 0) * k) % all + all) % all, cut = [];
			for (const l of lines) {
				let n = 0, left = off, now = null;
				while (left >= dash[n])
					(left -= dash[n], n = (n + 1) % dash.length);
				left = dash[n] - left;
				if (!(n & 1))
					cut.push(now = [l[0]]);
				for (let j = 1; j < l.length; j++) {
					let [ax, ay] = l[j - 1];
					const [bx, by] = l[j];
					for (let d; (d = Math.hypot(bx - ax, by - ay)) > left;) {
						(ax += (bx - ax) * left / d, ay += (by - ay) * left / d);
						if (now)
							now.push([ax, ay]);
						n = (n + 1) % dash.length;
						left = dash[n];
						now = null;
						if (!(n & 1))
							cut.push(now = [[ax, ay]]);
						if (cut.length > 100000)
							return false;
					}
					left -= Math.hypot(bx - ax, by - ay);
					if (now)
						now.push([bx, by]);
				}
			}
			lines = cut;
		}
		if (prop('vector-effect', 'none') === 'non-scaling-stroke') {	// (as wide on the screen whatever its scale)
			const m = svgctm(this, true);
			if (m) {
				const at = ([px, py]) => [m[0] * px + m[2] * py + m[4], m[1] * px + m[3] * py + m[5]];
				[x, y] = at([x, y]);
				lines = lines.map((l) => l.map(at));
			}
		}
		const within = (...q) => {	// whether x, y is in the polygon q, a convex one
			let s = 0;
			for (let k = 0; k < q.length; k++) {
				const [ax, ay] = q[k], [bx, by] = q[(k + 1) % q.length], t = Math.sign((bx - ax) * (y - ay) - (by - ay) * (x - ax));
				if (t && s && t !== s)
					return false;
				s = t || s;
			}
			return true;
		};
		const near = ([px, py]) => Math.hypot(x - px, y - py) <= hw;
		return lines.some((l) => {
			if (l.length < 2)
				return l.length && cap === 'round' && near(l[0]);
			const n = l.length, round = shut(l), dir = l.slice(1).map((q, k) => { const h = Math.hypot(q[0] - l[k][0], q[1] - l[k][1]) || 1; return [(q[0] - l[k][0]) / h, (q[1] - l[k][1]) / h, h]; });
			for (let k = 0; k < n - 1; k++) {
				const [dx, dy, h] = dir[k], [ax, ay] = l[k], t = (x - ax) * dx + (y - ay) * dy, sq = cap === 'square' && !round;
				if (t >= (sq && !k ? -hw : 0) && t <= h + (sq && k === n - 2 ? hw : 0) && Math.abs((x - ax) * dy - (y - ay) * dx) <= hw)
					return true;
				if (k === n - 2 && !round)
					break;
				const p = l[k + 1], [ex, ey] = dir[k === n - 2 ? 0 : k + 1], cross = dx * ey - dy * ex, dot = dx * ex + dy * ey;
				if (join === 'round' || dot > 0.98) {	// (a curve's own lines meet so)
					if (near(p))
						return true;
					continue;
				}
				const s = cross > 0 ? 1 : -1, a = [p[0] + s * dy * hw, p[1] - s * dx * hw], b = [p[0] + s * ey * hw, p[1] - s * ex * hw];
				const sin = Math.sqrt((1 + dot) / 2);	// (of half the angle between them)
				if (join.startsWith('miter') && sin > 1e-6 && 1 / sin <= (isNaN(limit) ? 4 : limit)) {
					const mx = (a[0] + b[0]) / 2 - p[0], my = (a[1] + b[1]) / 2 - p[1], ml = Math.hypot(mx, my) || 1, r = hw / sin / ml;
					if (within(p, a, [p[0] + mx * r, p[1] + my * r], b))
						return true;
				} else if (within(p, a, b))
					return true;
			}
			return cap === 'round' && !round && (near(l[0]) || near(l[n - 1]));
		});
	}

}
svgmembers(SVGGeometryElement, 'pathLength:N');

class SVGSVGElement extends SVGGraphicsElement {
	// a script's zoom and pan of the whole drawing: page.b draws it so
	_pan() { return (N.attr(idof(this), '\u0000svgpan') || '1 0 0').split(' ').map(Number); }
	_setpan(k, v) { const p = this._pan(); p[k] = +v; if (p.every(isFinite) && !this.ownerSVGElement) setattr(idof(this), '\u0000svgpan', p.join(' ')); }
	get currentScale() { return this._pan()[0]; }
	set currentScale(v) { this._setpan(0, flt(v)); }
	get currentTranslate() {
		return same(this, 'currentTranslate', () => {
			const p = new SVGPoint(KEY), el = this;
			p._own = {_ro: false, _sync() { [, p._x, p._y] = el._pan(); }, _put() { const {_x: x, _y: y} = p; (el._setpan(1, x), el._setpan(2, y)); }};
			return p;
		});
	}
	createSVGPoint() { return new SVGPoint(KEY); }
	// what feature tests ask for (Modernizr's svg test: createSVGRect,
	// without which python.org hid its icons as a browser without SVG)
	createSVGRect() { return new SVGRect(KEY); }
	createSVGMatrix() { return new SVGMatrix(KEY); }
	createSVGTransform() { return new SVGTransform(KEY); }
	createSVGTransformFromMatrix(m = {}) { const t = new SVGTransform(KEY); t.setMatrix(m); return t; }
	createSVGNumber() { return new SVGNumber(KEY); }
	createSVGLength() { return new SVGLength(KEY); }
	createSVGAngle() { return new SVGAngle(KEY); }
	getElementById(id) { id = str(id); for (const e of this.getElementsByTagName('*')) if (e.id === id) return e; return null; }
	_near(rect, ref, whole) {
		if (!(rect instanceof SVGRect || rect instanceof DOMRectReadOnly))
			throw new TypeError("parameter 1 is not of type 'SVGRect'.");
		const top = ref instanceof SVGElement ? ref : this;
		return new NodeList(KEY, [...top.getElementsByTagName('*')].filter((e) => (e instanceof SVGGeometryElement || /^(image|text|use)$/.test(e.localName)) && this._meets(e, rect, whole)));
	}
	_meets(e, r, whole) {
		const b = N.bbox(idof(e)), m = svgctm(e, true), v = svgctm(this, true), i = v && cinv(v);
		if (b.length !== 4 || !m || !i)
			return false;
		const t = cmul(i, m), xs = [], ys = [];
		for (const [x, y] of [[b[0], b[1]], [b[0] + b[2], b[1]], [b[0], b[1] + b[3]], [b[0] + b[2], b[1] + b[3]]])
			(xs.push(t[0] * x + t[2] * y + t[4]), ys.push(t[1] * x + t[3] * y + t[5]));
		const [x0, x1, y0, y1] = [Math.min(...xs), Math.max(...xs), Math.min(...ys), Math.max(...ys)];
		if (!(r.width > 0 && r.height > 0))
			return false;
		return whole ? x0 >= r.x && y0 >= r.y && x1 <= r.x + r.width && y1 <= r.y + r.height : x1 > r.x && y1 > r.y && x0 < r.x + r.width && y0 < r.y + r.height;
	}
	getIntersectionList(rect, ref) { return this._near(rect, ref, false); }
	getEnclosureList(rect, ref) { return this._near(rect, ref, true); }
	checkIntersection(e, rect) { if (!(e instanceof SVGElement) || !(rect instanceof SVGRect || rect instanceof DOMRectReadOnly)) throw new TypeError("parameter 1 is not of type 'SVGElement'."); return this._meets(e, rect, false); }
	checkEnclosure(e, rect) { if (!(e instanceof SVGElement) || !(rect instanceof SVGRect || rect instanceof DOMRectReadOnly)) throw new TypeError("parameter 1 is not of type 'SVGElement'."); return this._meets(e, rect, true); }
	deselectAll() { SELECTION.removeAllRanges(); }
	suspendRedraw(ms) { return 0; }
	unsuspendRedraw(id) {}
	unsuspendRedrawAll() {}
	forceRedraw() {}
}
svgmembers(SVGSVGElement, 'x:L y:L width:L100% height:L100% ' + FIT);

// Where a <text>'s characters are (SVG 2 §11.5), for what a script asks
// of them: its own reckoning, of the same fonts, beside readsvg's drawing.
// A record each: {c, el: the innermost element it is in, in: all of them,
// x, y: where it begins, a: its advance, r: how it is turned, up, down:
// its font above and below that}
const SVGTEXTS = new WeakMap();
let svgmeasure = null;
function svgfont(el) {
	const t = computedstyle(idof(el)), c = svgmeasure || (svgmeasure = htmlel('canvas').getContext('2d')), px = (v) => parseFloat(v) || 0;
	const font = `${t.fontStyle} ${t.fontWeight} ${t.fontSize} ${t.fontFamily}`;
	c.font = font;
	const m = c.measureText('x'), up = m.fontBoundingBoxAscent, down = m.fontBoundingBoxDescent, size = px(t.fontSize) || 16;
	const wide = (s) => { c.font = font; return c.measureText(s).width; };
	const base = {hanging: 0.8 * up, middle: size / 4, central: (up - down) / 2, mathematical: up / 2, 'text-before-edge': up, 'text-top': up, 'text-after-edge': -down, 'text-bottom': -down, ideographic: -down};
	return {wide, up, down, size, wm: t.writingMode, turn: t.textOrientation, ls: px(t.letterSpacing), ws: px(t.wordSpacing), pre: /^(pre|break-spaces)/.test(t.whiteSpace), anchor: t.textAnchor, rtl: t.direction === 'rtl', base: base[t.dominantBaseline] || 0};
}
const upright = (c) => /[\u1100-\u11ff\u2e80-\ua4cf\ua960-\ua97f\uac00-\ud7ff\uf900-\ufaff\ufe10-\ufe1f\ufe30-\ufe6f\uff01-\uff60\uffe0-\uffe7]/.test(c) || c.codePointAt(0) >= 0x1f000;
function svgtext(root) {
	const key = N.gen() + ' ' + N.taskno(), had = SVGTEXTS.get(root);
	if (had && had.key === key)
		return had.l;
	const l = [], fonts = new Map(), font = (e) => { let f = fonts.get(e); if (!f) fonts.set(e, f = svgfont(e)); return f; };
	let blank = true;	// (a blank before is dropped)
	const walk = (el, within) => {
		const all = [...within, el], from = l.length, name = el.localName;
		if (N.computed(idof(el), 'display') === 'none')
			return;
		const path = name === 'textPath' ? el : null;
		for (const k of el.childNodes) {
			if (k.nodeType === 3) {
				let o = -1, node = idof(k);
				const f = font(el), pre = f.pre || el.closest('[*|space]')?.getAttributeNS('http://www.w3.org/XML/1998/namespace', 'space') === 'preserve';
				for (const c of k.data) {
					(o++, c.length > 1 && o++);	// (its last unit's place)
					const w = /[\t\n\r ]/.test(c);
					if (w && !pre && blank)
						continue;
					blank = w && !pre;
					l.push({c: w ? ' ' : c, el, in: all, soft: blank, node, o});
				}
			} else if (k instanceof SVGTextContentElement)
				walk(k, all);
			else if (k.localName === 'a')
				walk(k, all);
		}
		if (path)
			for (let i = from; i < l.length; i++)
				l[i].path = path;
		// its lists of places, a character's nearest element's first
		for (const a of ['x', 'y', 'dx', 'dy', 'rotate']) {
			const v = el[a] && el[a].animVal;
			if (!v || path)
				continue;
			const n = v.length;
			for (let i = from; i < l.length && (i - from < n || a === 'rotate' && n); i++)
				if (l[i][a] === undefined)
					l[i][a] = v[Math.min(i - from, n - 1)].value;
		}
	};
	walk(root, []);
	if (l.length && l[l.length - 1].soft)
		l.pop();
	SVGTEXTS.set(root, {key, l});
	// advances: with what is before it in its run, as a font kerns
	for (let i = 0, run = '', w = 0; i < l.length; i++) {
		const h = l[i], f = font(h.el);
		if (!i || l[i - 1].el !== h.el || h.x !== undefined || h.y !== undefined)
			(run = '', w = 0);
		run += h.c;
		const t = f.wide(run);
		(h.f = f, h.a = t - w + f.ls + (h.c === ' ' ? f.ws : 0), w = t);
		h.across = /^vertical/.test(f.wm) && (f.turn === 'upright' || f.turn !== 'sideways' && upright(h.c));	// (upright in a vertical line)
		if (h.across)
			h.a = f.size + f.ls;
		(h.up = f.up, h.down = f.down, h.gap = 0);
	}
	const outer = l.length ? font(root) : null, wm = outer ? outer.wm : '', down = wm.startsWith('vertical') || wm === 'sideways-rl' ? 1 : wm === 'sideways-lr' ? -1 : 0;
	// a length asked for: more between them, or all of it stretched
	const els = [root, ...root.querySelectorAll('tspan, textPath')].reverse();
	for (const e of els) {
		if (N.attr(idof(e), 'textLength') === null || !e.textLength)
			continue;
		const want = e.textLength.animVal.value, its = l.filter((h) => h.in.includes(e)), sum = its.reduce((t, h) => t + h.a + h.gap, 0);
		if (!its.length || !(want >= 0) || !sum)
			continue;
		if (e.lengthAdjust.animVal === 2)
			for (const h of its)
				(h.a *= want / sum, h.gap *= want / sum);
		else if (its.length > 1)
			for (const h of its.slice(0, -1))
				h.gap += (want - sum) / (its.length - 1);
	}
	let x = 0, y = 0, chunk = [], cx = 0, cy = 0;
	const anchored = () => {	// the chunk where its text-anchor puts it
		if (chunk.length) {
			const last = chunk[chunk.length - 1], w = last.at + last.a, a = chunk[0].f.anchor, k = a === 'middle' ? 0.5 : (a === 'end') !== chunk[0].f.rtl ? 1 : 0;
			for (const h of chunk)
				if (h.path)
					h.at -= w * k;
				else if (down)
					h.y -= down * w * k;
				else
					h.x -= w * k;
		}
		chunk = [];
	};
	for (let i = 0; i < l.length; i++) {
		const h = l[i], first = h.path && (!i || l[i - 1].path !== h.path);
		if (h.x !== undefined || h.y !== undefined || first)
			anchored();
		if (h.x !== undefined)
			x = h.x;
		if (h.y !== undefined)
			y = h.y;
		(x += h.dx || 0, y += h.dy || 0);
		if (!chunk.length)
			[cx, cy] = [x, y];
		h.at = h.path && first ? 0 : chunk.length ? chunk[chunk.length - 1].at + chunk[chunk.length - 1].a + chunk[chunk.length - 1].gap + (h.dx || 0) : 0;
		(h.x = x, h.y = y);
		if (down)
			y += down * (h.a + h.gap);
		else
			x += h.a + h.gap;
		h.r = (h.rotate || 0) + (down ? h.across ? 0 : 90 * down : 0);
		chunk.push(h);
	}
	anchored();
	// along paths: a character's middle where it falls, turned as the path is there
	for (const [p, its] of Map.groupBy(l.filter((h) => h.path), (h) => h.path)) {
		const g = svgpathof(p);
		if (!g) {
			for (const h of its)
				h.off = true;
			continue;
		}
		const {lines, len, scale} = g, so = p.startOffset.animVal, start = so.unitType === 2 ? so.valueInSpecifiedUnits / 100 * len : so.value * scale;
		for (const h of its) {
			let s = start + h.at + h.a / 2;
			if (s < 0 || s > len) {
				h.off = true;
				[h.x, h.y] = lines[0][0];
				continue;
			}
			let q = null;
			for (const c of lines)
				for (let k = 1; k < c.length && !q; k++) {
					const [ax, ay] = c[k - 1], [bx, by] = c[k], w = Math.hypot(bx - ax, by - ay);
					if (w > 0 && s <= w)
						q = [ax + (bx - ax) * s / w, ay + (by - ay) * s / w, Math.atan2(by - ay, bx - ax)];
					else
						s -= w;
				}
			if (!q) {
				const c = lines[lines.length - 1];
				q = [...c[c.length - 1], 0];
			}
			const t = q[2] + (down < 0 ? Math.PI : 0);
			(h.x = q[0] - h.a / 2 * Math.cos(q[2]), h.y = q[1] - h.a / 2 * Math.sin(q[2]), h.r = t * 180 / Math.PI + (h.rotate || 0) - (h.across ? 90 : 0));
			h.along = q[2];
		}
	}
	return l;
}
// the path a textPath's text is on, as lines, its length, and what its
// own lengths are to be multiplied by for it
function svgpathof(p) {
	const own = N.attr(idof(p), 'path'), lines = (d) => {
		const t = new CPath();
		svgpath(t, d);
		return t.lines().map((c) => c.closed ? [...c, c[0]] : c).filter((c) => c.length);
	};
	let l = own ? lines(own) : [], scale = 1;
	const h = N.attr(idof(p), 'href') || N.attr(idof(p), 'xlink:href'), t = h && h[0] === '#' ? document.getElementById(h.slice(1)) : null;
	const measure = (l) => l.reduce((t, c) => { for (let k = 1; k < c.length; k++) t += Math.hypot(c[k][0] - c[k - 1][0], c[k][1] - c[k - 1][1]); return t; }, 0);
	if (!l.length && t instanceof SVGGeometryElement) {
		l = t._path().lines().map((c) => c.closed ? [...c, c[0]] : c).filter((c) => c.length);
		const m = svgown(t);
		l = l.map((c) => c.map(([x, y]) => [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]]));
		const n = N.attr(idof(t), 'pathLength');
		if (n !== null && +n > 0)
			scale = measure(l) / +n;
	}
	return l.length ? {lines: l, len: measure(l), scale} : null;
}

class SVGTextContentElement extends SVGGraphicsElement {
	_chars() {	// its characters; one of two units is there twice
		let r = this;
		while (r.localName !== 'text' && r.parentNode instanceof SVGElement)
			r = r.parentNode;
		if (!(r instanceof SVGTextContentElement) || !this.isConnected)
			return [];
		const l = [];
		for (const h of svgtext(r))
			if (h.in.includes(this))
				for (let k = 0; k < h.c.length; k++)
					l.push(h);
		return l;
	}
	_char(k) {
		k >>>= 0;
		const s = this._chars();
		if (k >= s.length)
			throw domerr('IndexSizeError', `The charnum provided (${k}) is greater than or equal to the maximum bound (${s.length}).`);
		return s[k];
	}
	getNumberOfChars() { return this._chars().length; }
	getComputedTextLength() { return Math.fround([...new Set(this._chars())].reduce((t, h) => t + h.a, 0)); }
	getSubStringLength(k, n) { this._char(k); return Math.fround([...new Set(this._chars().slice(k >>> 0, (k >>> 0) + (n >>> 0)))].reduce((t, h) => t + h.a, 0)); }
	getStartPositionOfChar(k) { const h = this._char(k); return new SVGPoint(KEY, Math.fround(h.x), Math.fround(h.y)); }
	getEndPositionOfChar(k) {
		const h = this._char(k), wm = h.in[0] && computedstyle(idof(h.in[0])).writingMode, t = h.along !== undefined ? h.along : wm === 'sideways-lr' ? -Math.PI / 2 : wm === 'horizontal-tb' ? 0 : Math.PI / 2;
		return new SVGPoint(KEY, Math.fround(h.x + h.a * Math.cos(t)), Math.fround(h.y + h.a * Math.sin(t)));
	}
	_box(h) {	// before it is turned, about where it begins
		if (h.across)
			return [-h.f.size / 2, 0, h.f.size, h.a];
		const b = h.f.wm.startsWith('horizontal') ? h.f.base : (h.up - h.down) / 2;	// (a vertical line's middle is its baseline)
		return [0, b - h.up, h.a, h.up + h.down];
	}
	getExtentOfChar(k) { return new SVGRect(KEY, ...this._extent(this._char(k))); }
	_extent(h) {
		const [x, y, w, t] = this._box(h), r = h.r * Math.PI / 180, c = Math.abs(h.r % 360) < 1e-9 ? 1 : Math.cos(r), s = c === 1 ? 0 : Math.sin(r);
		const xs = [], ys = [];
		for (const [p, q] of [[x, y], [x + w, y], [x, y + t], [x + w, y + t]])
			(xs.push(h.x + p * c - q * s), ys.push(h.y + p * s + q * c));
		return [Math.min(...xs), Math.min(...ys), Math.max(...xs) - Math.min(...xs), Math.max(...ys) - Math.min(...ys)];
	}
	getRotationOfChar(k) { return Math.fround(this._char(k).r); }
	getCharNumAtPosition(pt = {}) {
		const l = this._chars();
		for (let k = l.length - 1; k >= 0; k--) {
			const h = l[k], r = -h.r * Math.PI / 180, px = pt.x - h.x, py = pt.y - h.y, X = px * Math.cos(r) - py * Math.sin(r), Y = px * Math.sin(r) + py * Math.cos(r), [x, y, w, t] = this._box(h);
			if (!h.off && X >= x && X < x + w && Y >= y && Y < y + t)
				return l.indexOf(h);
		}
		return -1;
	}
	selectSubString(k, n) { this._char(k); }
}
svgmembers(SVGTextContentElement, 'textLength:L lengthAdjust:Espacing,spacing,spacingAndGlyphs');
svgconsts(SVGTextContentElement, 'LENGTHADJUST_', 'spacing,spacingAndGlyphs');
// where in the view characters from to to of text node i of an SVG's text
// are, a box for each run of them side by side; null if it is in none
function svgtextrects(i, from, to) {
	const p = wrap(N.parent(i)), e = p instanceof SVGTextContentElement ? p : p instanceof SVGElement ? p.closest('text') : null;
	if (!e)
		return null;
	const m = svgctm(e, true), r = [];
	let last = null;
	if (m)
		for (const h of new Set(e._chars())) {
			if (h.node !== i || h.o < from || h.o >= to || h.off)
				continue;
			const [x, y, w, t] = e._extent(h), q = [[x, y], [x + w, y], [x, y + t], [x + w, y + t]].map(([x, y]) => [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]]);
			const X = q.map((v) => v[0]), Y = q.map((v) => v[1]), b = [Math.min(...X), Math.min(...Y), Math.max(...X), Math.max(...Y)];
			if (last && Math.abs(last[1] - b[1]) < 0.01 && Math.abs(last[3] - b[3]) < 0.01 && Math.abs(last[2] - b[0]) < 0.01)
				last[2] = b[2];
			else
				r.push(last = b);
		}
	return r.map((b) => new DOMRect(b[0], b[1], b[2] - b[0], b[3] - b[1]));
}
class SVGTextPositioningElement extends SVGTextContentElement {}
svgmembers(SVGTextPositioningElement, 'x:l y:l dx:l dy:l rotate:n');
class SVGGradientElement extends SVGElement {}
svgmembers(SVGGradientElement, `gradientUnits:EobjectBoundingBox,${SVGBOTH} gradientTransform:T spreadMethod:Epad,pad,reflect,repeat href:S`);
svgconsts(SVGGradientElement, 'SVG_SPREADMETHOD_', 'pad,reflect,repeat');
class SVGComponentTransferFunctionElement extends SVGElement {}
svgmembers(SVGComponentTransferFunctionElement, 'type:Eidentity,identity,table,discrete,linear,gamma tableValues:n slope:N1 intercept:N amplitude:N1 exponent:N1 offset:N');
svgconsts(SVGComponentTransferFunctionElement, 'SVG_FECOMPONENTTRANSFER_TYPE_', 'identity,table,discrete,linear,gamma');

// an animation element: its times are smil.js's, what it makes of its attribute smil.b's
class SVGAnimationElement extends SVGElement {
	get targetElement() {
		const h = N.attr(idof(this), 'href') || N.attr(idof(this), 'xlink:href'), t = h ? document.getElementById(h.slice(1)) : this.parentElement;
		return t instanceof SVGElement ? t : null;
	}
	getSimpleDuration() {
		const t = smilclock(N.attr(idof(this), 'dur') || '');
		if (isNaN(t))
			throw domerr('NotSupportedError', 'No simple duration defined.');
		return Math.fround(t);
	}
}
svgmembers(SVGAnimationElement, TESTS);
for (const t of ['begin', 'end', 'repeat'])	// (onend is told of endEvent)
	defineProperty(SVGAnimationElement.prototype, 'on' + t, {
		get() { const m = HANDLERS.get(this), k = t + 'Event', h = m && m.has(k) ? m.get(k) : attrhandler(this, k); return h === undefined ? null : h; },
		set(f) {
			let m = HANDLERS.get(this);
			if (!m)
				HANDLERS.set(this, m = new Map());
			m.set(t + 'Event', typeof f === 'function' ? f : null);
		}, configurable: true, enumerable: true});

// the rest by table: name, tags, base, members; then constants
const SVGCLASSES = {SVGElement, SVGGraphicsElement, SVGGeometryElement, SVGSVGElement, SVGTextContentElement, SVGTextPositioningElement, SVGGradientElement,
	SVGComponentTransferFunctionElement, SVGAnimationElement, SVGUnitTypes, SVGNumber, SVGLength, SVGAngle, SVGPoint, SVGRect, SVGMatrix, SVGTransform,
	SVGNumberList, SVGLengthList, SVGPointList, SVGStringList, SVGTransformList, SVGPreserveAspectRatio, SVGAnimatedAngle, SVGAnimatedLength,
	SVGAnimatedLengthList, SVGAnimatedNumberList, SVGAnimatedPreserveAspectRatio, SVGAnimatedRect, SVGAnimatedTransformList, SVGAnimatedBoolean,
	SVGAnimatedEnumeration, SVGAnimatedInteger, SVGAnimatedNumber, SVGAnimatedString};
const SVGTAGS = Object.create(null);	// an element's class by its tag
SVGTAGS.svg = SVGSVGElement;
SVGTAGS.animateColor = SVGAnimationElement;
if (!INWORKER) {	// (none of them is a worker's)
	const G1 = SVGGraphicsElement, G2 = SVGGeometryElement, E = SVGElement, P = SVGTextPositioningElement, M = SVGAnimationElement, F = SVGComponentTransferFunctionElement;
	const LIGHT = 'kernelUnitLengthX=kernelUnitLength:1 kernelUnitLengthY=kernelUnitLength:2', in1 = 'in1=in:S', DEV = 'stdDeviationX=stdDeviation:1 stdDeviationY=stdDeviation:2';
	const EDGES = 'duplicate,wrap,none', BLENDS = 'normal,multiply,screen,darken,lighten,overlay,color-dodge,color-burn,hard-light,soft-light,difference,exclusion,hue,saturation,color,luminosity';
	const T = [
		['A', 'a', G1, 'target:S href:S'], ['Animate', 'animate', M], ['AnimateMotion', 'animateMotion', M], ['AnimateTransform', 'animateTransform', M], ['Set', 'set', M],
		['Circle', 'circle', G2, 'cx:L cy:L r:L'], ['ClipPath', 'clipPath', E, `transform:T clipPathUnits:EuserSpaceOnUse,${SVGBOTH}`], ['Defs', 'defs', G1], ['Desc', 'desc', E],
		['Ellipse', 'ellipse', G2, 'cx:L cy:L rx:L ry:L'],
		['FEBlend', 'feBlend', E, `${in1} in2:S mode:Enormal,${BLENDS} ${PRIMITIVE}`, ['SVG_FEBLEND_MODE_', BLENDS]],
		['FEColorMatrix', 'feColorMatrix', E, `${in1} type:Ematrix,matrix,saturate,hueRotate,luminanceToAlpha values:n ${PRIMITIVE}`, ['SVG_FECOLORMATRIX_TYPE_', 'matrix,saturate,hueRotate,luminanceToAlpha']],
		['FEComponentTransfer', 'feComponentTransfer', E, `${in1} ${PRIMITIVE}`],
		['FEComposite', 'feComposite', E, `${in1} in2:S operator:Eover,over,in,out,atop,xor,arithmetic k1:N k2:N k3:N k4:N ${PRIMITIVE}`, ['SVG_FECOMPOSITE_OPERATOR_', 'over,in,out,atop,xor,arithmetic']],
		['FEConvolveMatrix', 'feConvolveMatrix', E, `${in1} orderX=order:13 orderY=order:23 kernelMatrix:n divisor:N1 bias:N targetX:I targetY:I edgeMode:Eduplicate,${EDGES} ${LIGHT} preserveAlpha:B ${PRIMITIVE}`, ['SVG_EDGEMODE_', EDGES]],
		['FEDiffuseLighting', 'feDiffuseLighting', E, `${in1} surfaceScale:N1 diffuseConstant:N1 ${LIGHT} ${PRIMITIVE}`],
		['FEDisplacementMap', 'feDisplacementMap', E, `${in1} in2:S scale:N xChannelSelector:EA,R,G,B,A yChannelSelector:EA,R,G,B,A ${PRIMITIVE}`, ['SVG_CHANNEL_', 'R,G,B,A']],
		['FEDistantLight', 'feDistantLight', E, 'azimuth:N elevation:N'],
		['FEDropShadow', 'feDropShadow', E, `${in1} dx:N2 dy:N2 stdDeviationX=stdDeviation:12 stdDeviationY=stdDeviation:22 ${PRIMITIVE}`],
		['FEFlood', 'feFlood', E, PRIMITIVE], ['FEFuncA', 'feFuncA', F], ['FEFuncB', 'feFuncB', F], ['FEFuncG', 'feFuncG', F], ['FEFuncR', 'feFuncR', F],
		['FEGaussianBlur', 'feGaussianBlur', E, `${in1} ${DEV} edgeMode:Enone,${EDGES} ${PRIMITIVE}`, ['SVG_EDGEMODE_', EDGES]],
		['FEImage', 'feImage', E, `preserveAspectRatio:P crossOrigin=crossorigin:S href:S ${PRIMITIVE}`], ['FEMerge', 'feMerge', E, PRIMITIVE], ['FEMergeNode', 'feMergeNode', E, in1],
		['FEMorphology', 'feMorphology', E, `${in1} operator:Eerode,erode,dilate radiusX=radius:1 radiusY=radius:2 ${PRIMITIVE}`, ['SVG_MORPHOLOGY_OPERATOR_', 'erode,dilate']],
		['FEOffset', 'feOffset', E, `${in1} dx:N dy:N ${PRIMITIVE}`], ['FEPointLight', 'fePointLight', E, 'x:N y:N z:N'],
		['FESpecularLighting', 'feSpecularLighting', E, `${in1} surfaceScale:N1 specularConstant:N1 specularExponent:N1 ${LIGHT} ${PRIMITIVE}`],
		['FESpotLight', 'feSpotLight', E, 'x:N y:N z:N pointsAtX:N pointsAtY:N pointsAtZ:N specularExponent:N1 limitingConeAngle:N'], ['FETile', 'feTile', E, `${in1} ${PRIMITIVE}`],
		['FETurbulence', 'feTurbulence', E, `baseFrequencyX=baseFrequency:1 baseFrequencyY=baseFrequency:2 numOctaves:I1 seed:N stitchTiles:EnoStitch,stitch,noStitch type:Eturbulence,fractalNoise,turbulence ${PRIMITIVE}`, ['SVG_TURBULENCE_TYPE_', 'fractalNoise,turbulence'], ['SVG_STITCHTYPE_', 'stitch,noStitch']],
		['Filter', 'filter', E, `filterUnits:EobjectBoundingBox,${SVGBOTH} primitiveUnits:EuserSpaceOnUse,${SVGBOTH} x:L-10% y:L-10% width:L120% height:L120%`],
		['ForeignObject', 'foreignObject', G1, BOX], ['G', 'g', G1], ['Image', 'image', G1, `${BOX} preserveAspectRatio:P href:S`], ['Line', 'line', G2, 'x1:L y1:L x2:L y2:L'],
		['LinearGradient', 'linearGradient', SVGGradientElement, 'x1:L0% y1:L0% x2:L100% y2:L0%'],
		['Marker', 'marker', E, `refX:L refY:L markerUnits:EstrokeWidth,userSpaceOnUse,strokeWidth markerWidth:L3 markerHeight:L3 orientType=orient:o orientAngle=orient:A ${FIT}`, ['SVG_MARKERUNITS_', 'userSpaceOnUse,strokeWidth'], ['SVG_MARKER_ORIENT_', 'auto,angle,auto-start-reverse']],
		['Mask', 'mask', E, `maskUnits:EobjectBoundingBox,${SVGBOTH} maskContentUnits:EuserSpaceOnUse,${SVGBOTH} x:L-10% y:L-10% width:L120% height:L120%`],
		['Metadata', 'metadata', E], ['MPath', 'mpath', E, 'href:S'], ['Path', 'path', G2],
		['Pattern', 'pattern', E, `patternUnits:EobjectBoundingBox,${SVGBOTH} patternContentUnits:EuserSpaceOnUse,${SVGBOTH} patternTransform:T ${BOX} ${FIT} href:S`],
		['Polygon', 'polygon', G2, 'points:p animatedPoints:p'], ['Polyline', 'polyline', G2, 'points:p animatedPoints:p'],
		['RadialGradient', 'radialGradient', SVGGradientElement, 'cx:L50% cy:L50% r:L50% fx:L50% fy:L50% fr:L0%'], ['Rect', 'rect', G2, `${BOX} rx:L ry:L`],
		['Script', 'script', E, 'href:S'], ['Stop', 'stop', E, 'offset:O'], ['Style', 'style', E], ['Switch', 'switch', G1], ['Symbol', 'symbol', G1, FIT], ['Text', 'text', P],
		['TextPath', 'textPath', SVGTextContentElement, 'startOffset:L method:Ealign,align,stretch spacing:Eexact,auto,exact side:Eleft,left,right href:S', ['TEXTPATH_METHODTYPE_', 'align,stretch'], ['TEXTPATH_SPACINGTYPE_', 'auto,exact'], ['TEXTPATH_SIDETYPE_', 'left,right']],
		['Title', 'title', E], ['TSpan', 'tspan', P], ['Use', 'use', G1, `${BOX} href:S`], ['View', 'view', E, FIT],
	];
	for (const [n, tag, B, l, ...c] of T) {
		const C = SVGCLASSES[`SVG${n}Element`] = SVGTAGS[tag] = class extends B {};
		if (l)
			svgmembers(C, l);
		for (const x of c)
			svgconsts(C, ...x);
	}
	const {SVGAElement, SVGStyleElement, SVGScriptElement, SVGImageElement, SVGMarkerElement} = SVGCLASSES;
	reflect(SVGAElement, [['download'], ['ping'], ['rel'], ['relList', 'rel', 't'], ['hreflang'], ['type'], REFERRER]);
	urlparts(SVGAElement, (a) => { const h = a.href.baseVal; return N.attr(idof(a), a.href._name()) === null ? null : parseurl(h, baseurl()); }, (a, v) => { a.href.baseVal = v; });
	reflect(SVGStyleElement, [['type'], ['media'], ['title']]);
	for (const k of ['disabled', 'sheet'])
		defineProperty(SVGStyleElement.prototype, k, Object.getOwnPropertyDescriptor(G.HTMLStyleElement.prototype, k));
	reflect(SVGScriptElement, [['type'], CROSSORIGIN, REFERRER]);
	defineProperty(SVGScriptElement.prototype, 'async', Object.getOwnPropertyDescriptor(G.HTMLScriptElement.prototype, 'async'));
	reflect(SVGImageElement, [CROSSORIGIN, REFERRER]);
	hidden(SVGImageElement.prototype, DECODE);
	reflect(SVGMarkerElement, [['orient']]);
	hidden(SVGMarkerElement.prototype, {
		setOrientToAuto() { setattr(idof(this), 'orient', 'auto'); },
		setOrientToAngle(a) {
			if (!(a instanceof SVGAngle))
				throw new TypeError("parameter 1 is not of type 'SVGAngle'.");
			setattr(idof(this), 'orient', a.valueAsString);
		},
	});
	for (const n of ['FEGaussianBlur', 'FEDropShadow'])
		hidden(SVGCLASSES[`SVG${n}Element`].prototype, {setStdDeviation(x, y) { setattr(idof(this), 'stdDeviation', fltstr(flt(x)) + ', ' + fltstr(flt(y))); }});
}
defineProperty(SVGCommaList, 'name', {value: 'SVGStringList', configurable: true});
Object.setPrototypeOf(SVGCommaList.prototype, SVGStringList.prototype);

// each as Web IDL has an interface: its name, its attributes and operations
// refusing what is none of its, and calls with too few arguments
function svgidl(n) {
	const C = SVGCLASSES[n], P = C.prototype;
	defineProperty(C, 'name', {value: n, configurable: true});
	defineProperty(C, 'length', {value: 0, configurable: true});
	defineProperty(P, Symbol.toStringTag, {value: n, configurable: true});
	const names = Object.getOwnPropertyNames(P);
	if (names.length === 1 + (SVGMEMBERS.get(C) || 0))
		return;
	strict(C, 0, C !== SVGElement);	// (whose on... are handlerprops's)
	for (const k of names) {
		const d = Object.getOwnPropertyDescriptor(P, k), f = d.value;
		if (typeof f !== 'function' || k === 'constructor' || k[0] === '_')
			continue;
		d.value = {[k](...a) {
			if (!(this instanceof C))
				throw new TypeError('Illegal invocation');
			if (a.length < f.length)
				throw new TypeError(`Failed to execute '${k}' on '${n}': ${f.length} argument${f.length > 1 ? 's' : ''} required, but only ${a.length} present.`);
			return f.apply(this, a);
		}}[k];
		defineProperty(d.value, 'length', {value: f.length, configurable: true});
		defineProperty(P, k, d);
	}
}
if (!INWORKER)
	for (const n in SVGCLASSES)
		svgidl(n);
for (const C of [SVGNumberList, SVGLengthList, SVGPointList, SVGStringList, SVGTransformList])
	defineProperty(C.prototype, Symbol.iterator, {value: Array.prototype[Symbol.iterator], writable: true, configurable: true});

function smilclock(s) {
	const c = /^\s*(?:(\d+):)?([0-5]\d):([0-5]\d(?:\.\d+)?)\s*$/.exec(s);
	if (c)
		return (c[1] || 0) * 3600 + c[2] * 60 + +c[3];
	const m = /^\s*([-+]?[0-9.]+)(ms|s|min|h|)\s*$/.exec(s);
	return m ? m[1] * {ms: 0.001, s: 1, min: 60, h: 3600, '': 1}[m[2]] : NaN;
}
