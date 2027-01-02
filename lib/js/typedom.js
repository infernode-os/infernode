// typedom.js: the CSS Typed Object Model (part of dom.js, put where it
// has this file's name): values as objects, the maps of them an
// element's style attribute, a rule and a computed style give, and the
// arithmetic of numeric ones.  What a property takes and how it is
// written is declared.m's, by way of declared().

const typeerr = (s) => new TypeError(s);

class CSSStyleValue {
	constructor(key, s, prop) {
		if (key !== KEY)
			throw typeerr('Illegal constructor');
		if (s !== undefined)
			hidden(this, {_s: s, _prop: prop});	// (_prop: the property whose it is, and no other's)
	}
	toString() {
		if (!(this instanceof CSSStyleValue))
			throw typeerr('Illegal invocation');
		return this._s;
	}
	static parse(p, t) { return parsestyle(str(p), str(t))[0]; }
	static parseAll(p, t) { return parsestyle(str(p), str(t)); }
}
class CSSImageValue extends CSSStyleValue {
	constructor(key, s, u) { super(key, s); hidden(this, {_u: u}); }
}
class CSSKeywordValue extends CSSStyleValue {
	constructor(v) { super(KEY); hidden(this, {_v: ''}); this.value = v; }
	get value() { return this._v; }
	set value(v) {
		if ((v = str(v)) === '')
			throw typeerr("Failed to set the 'value' property on 'CSSKeywordValue': a keyword is not empty.");
		this._v = v;
	}
	toString() { return CSS.escape(this._v); }
}
const keywordish = (v) => v instanceof CSSKeywordValue ? v : new CSSKeywordValue(v);

// ---- numbers ----

const BASES = ['length', 'angle', 'time', 'frequency', 'resolution', 'flex', 'percent'];
const RELATIVE = ('em ex ch ic cap lh rem rex rch ric rcap rlh vw vh vi vb vmin vmax svw svh svi svb svmin svmax ' +
	'lvw lvh lvi lvb lvmin lvmax dvw dvh dvi dvb dvmin dvmax cqw cqh cqi cqb cqmin cqmax').split(' ');
// unit -> [its type, its canonical unit, how many of that it is]
const UNITS = new Map([['number', [null, 'number', 1]], ['percent', ['percent', 'percent', 1]],
	['px', ['length', 'px', 1]], ['cm', ['length', 'px', 96 / 2.54]], ['mm', ['length', 'px', 96 / 25.4]], ['q', ['length', 'px', 96 / 101.6]],
	['in', ['length', 'px', 96]], ['pt', ['length', 'px', 96 / 72]], ['pc', ['length', 'px', 16]],
	['deg', ['angle', 'deg', 1]], ['grad', ['angle', 'deg', 0.9]], ['rad', ['angle', 'deg', 180 / Math.PI]], ['turn', ['angle', 'deg', 360]],
	['s', ['time', 's', 1]], ['ms', ['time', 's', 0.001]], ['hz', ['frequency', 'hz', 1]], ['khz', ['frequency', 'hz', 1000]],
	['dppx', ['resolution', 'dppx', 1]], ['dpi', ['resolution', 'dppx', 1 / 96]], ['dpcm', ['resolution', 'dppx', 2.54 / 96]],
	['fr', ['flex', 'fr', 1]], ...RELATIVE.map((u) => [u, ['length', u, 1]])]);
const UNITNAMES = new Map([...UNITS.keys()].map((u) => [u.toLowerCase(), u]));
const unitof = (u) => UNITS.get(UNITNAMES.get(u));

// types: a power for each base there is, percentHint
function basetype(b) { return b ? {[b]: 1} : {}; }
function hinted(t, h) {
	const r = Object.assign({}, t);
	if (h !== 'percent' && r.percent) {
		r[h] = (r[h] || 0) + r.percent;
		delete r.percent;
		if (!r[h])
			delete r[h];
	}
	r.percentHint = h;
	return r;
}
const sametype = (a, b) => BASES.every((k) => (a[k] || 0) === (b[k] || 0));
function addtypes(a, b) {
	if (a.percentHint && b.percentHint && a.percentHint !== b.percentHint)
		return null;
	if (a.percentHint && !b.percentHint)
		b = hinted(b, a.percentHint);
	else if (b.percentHint && !a.percentHint)
		a = hinted(a, b.percentHint);
	if (sametype(a, b))
		return Object.assign({}, a);
	if ((a.percent || b.percent) && BASES.some((k) => k !== 'percent' && (a[k] || b[k])))
		for (const h of BASES) {
			if (h === 'percent')
				continue;
			const x = hinted(a, h), y = hinted(b, h);
			if (sametype(x, y))
				return x;
		}
	return null;
}
function multypes(a, b) {
	if (a.percentHint && b.percentHint && a.percentHint !== b.percentHint)
		return null;
	if (a.percentHint && !b.percentHint)
		b = hinted(b, a.percentHint);
	else if (b.percentHint && !a.percentHint)
		a = hinted(a, b.percentHint);
	const r = {};
	for (const k of BASES)
		if ((a[k] || 0) + (b[k] || 0))
			r[k] = (a[k] || 0) + (b[k] || 0);
	if (a.percentHint)
		r.percentHint = a.percentHint;
	return r;
}
const isnumber = (t) => BASES.every((k) => !t[k]) && !t.percentHint;
// whether t is one of base's, with the percentages it may have in it
const isbase = (t, base, pct) => BASES.every((k) => (t[k] || 0) === +(k === base)) && (pct ? !t.percentHint || t.percentHint === base : !t.percentHint) ||
	!!pct && BASES.every((k) => (t[k] || 0) === +(k === 'percent'));

function cssnum(v) {	// a bare number stands for CSS.number of it
	return v instanceof CSSNumericValue ? v : new CSSUnitValue(v, 'number');
}
function numtext(v) {
	if (!isFinite(v))
		return v !== v ? 'NaN' : v > 0 ? 'infinity' : '-infinity';
	const s = String(+v.toPrecision(15));
	return s.indexOf('e') < 0 ? s : s.indexOf('e-') > 0 ? (+v).toFixed(20).replace(/\.?0+$/, '') : s;
}

function numeric(v) {
	if (!(v instanceof CSSNumericValue))
		throw typeerr('Illegal invocation');
	return v;
}
class CSSNumericValue extends CSSStyleValue {
	constructor() { super(arguments[0]); }
	add(...v) { return numsum([numeric(this), ...v.map(cssnum)]); }
	sub(...v) { return numsum([numeric(this), ...v.map((x) => negated(cssnum(x)))]); }
	mul(...v) { return numproduct([numeric(this), ...v.map(cssnum)]); }
	div(...v) { return numproduct([numeric(this), ...v.map((x) => inverted(cssnum(x)))]); }
	min(...v) { return numpick(CSSMathMin, [numeric(this), ...v.map(cssnum)], Math.min); }
	max(...v) { return numpick(CSSMathMax, [numeric(this), ...v.map(cssnum)], Math.max); }
	equals(...v) { numeric(this); return v.every((x) => numequal(this, cssnum(x))); }
	type() { return Object.assign({}, numeric(this)._type); }
	to(unit) {
		numeric(this);
		if (!arguments.length)
			throw typeerr("Failed to execute 'to' on 'CSSNumericValue': 1 argument required, but only 0 present.");
		unit = UNITNAMES.get(lower(str(unit)));
		if (unit === undefined)
			throw domerr('SyntaxError', "Failed to execute 'to' on 'CSSNumericValue': Invalid unit for conversion");
		const s = sumvalue(this);
		if (!s || s.length > 1)
			throw typeerr("Failed to execute 'to' on 'CSSNumericValue': Invalid value for conversion");
		const u = ofsum(s[0]), r = u && converted(u, unit);
		if (!r)
			throw typeerr("Failed to execute 'to' on 'CSSNumericValue': Cannot convert to " + unit);
		return r;
	}
	toSum(...units) {
		numeric(this);
		units = units.map((u) => {
			const x = UNITNAMES.get(lower(str(u)));
			if (x === undefined)
				throw domerr('SyntaxError', "Failed to execute 'toSum' on 'CSSNumericValue': Invalid unit for conversion");
			return x;
		});
		const s = sumvalue(this), left = s && s.map(ofsum);
		if (!left || left.some((x) => !x))
			throw typeerr("Failed to execute 'toSum' on 'CSSNumericValue': Invalid value for conversion");
		if (!units.length) {
			left.sort((a, b) => a.unit < b.unit ? -1 : 1);
			return new CSSMathSum(...left);
		}
		const r = units.map((u) => {
			let t = 0;
			for (let k = 0; k < left.length;) {
				const c = converted(left[k], u);
				if (c)
					(t += c.value, left.splice(k, 1));
				else
					k++;
			}
			return new CSSUnitValue(t, u);
		});
		if (left.length)
			throw typeerr("Failed to execute 'toSum' on 'CSSNumericValue': Incompatible units");
		return new CSSMathSum(...r);
	}
	static parse(t) {
		const v = parsenumeric(str(t));
		if (!v)
			throw domerr('SyntaxError', "Failed to execute 'parse' on 'CSSNumericValue': Invalid math expression");
		return v;
	}
}
class CSSUnitValue extends CSSNumericValue {
	constructor(v, u) {
		if (arguments.length < 2)
			throw typeerr("Failed to construct 'CSSUnitValue': 2 arguments required, but only " + arguments.length + ' present.');
		super(KEY);
		const n = UNITNAMES.get(lower(str(u)));
		if (n === undefined)
			throw typeerr("Failed to construct 'CSSUnitValue': Invalid unit: " + u);
		hidden(this, {_v: 0, _u: n, _type: basetype(UNITS.get(n)[0])});
		this.value = v;
	}
	get value() { return this._v; }
	set value(v) {
		if (!isFinite(v = +v))
			throw typeerr("Failed to set the 'value' property on 'CSSUnitValue': The provided double value is non-finite.");
		this._v = v;
	}
	get unit() { return this._u; }
	toString() { return numtext(this._v) + (this._u === 'number' ? '' : this._u === 'percent' ? '%' : this._u); }
}
// (Web IDL 3.7.9: a value iterator's are Array's own)
const LISTMETHODS = {entries: Array.prototype.entries, keys: Array.prototype.keys, values: Array.prototype.values,
	forEach: Array.prototype.forEach, [Symbol.iterator]: Array.prototype.values};
class CSSNumericArray {
	constructor(key, l) {
		if (key !== KEY)
			throw typeerr('Illegal constructor');
		hidden(this, {_l: l});
		l.forEach((v, k) => { this[k] = v; });
	}
	get length() { return this._l.length; }
}
hidden(CSSNumericArray.prototype, LISTMETHODS);
class CSSMathValue extends CSSNumericValue {
	constructor(key, op, l, type) {
		super(key);
		if (!type)
			throw typeerr('Incompatible types');
		hidden(this, {_op: op, _l: l, _type: type});
	}
	get operator() { return this._op; }
	toString() { return mathtext(this, 0); }
}
function mathlist(C, op, l, f) {
	if (!l.length)
		throw domerr('SyntaxError', "Failed to construct '" + C + "': Arguments can't be empty");
	l = l.map(cssnum);
	return [KEY, op, l, l.slice(1).reduce((t, v) => t && f(t, v._type), l[0]._type)];
}
const mathvalues = (C) => defineProperty(C.prototype, 'values', {
	get() {
		if (!this._array)
			hidden(this, {_array: new CSSNumericArray(KEY, this._l)});
		return this._array;
	}, enumerable: true, configurable: true});
class CSSMathSum extends CSSMathValue { constructor(...l) { super(...mathlist('CSSMathSum', 'sum', l, addtypes)); } }
class CSSMathProduct extends CSSMathValue { constructor(...l) { super(...mathlist('CSSMathProduct', 'product', l, multypes)); } }
class CSSMathMin extends CSSMathValue { constructor(...l) { super(...mathlist('CSSMathMin', 'min', l, addtypes)); } }
class CSSMathMax extends CSSMathValue { constructor(...l) { super(...mathlist('CSSMathMax', 'max', l, addtypes)); } }
[CSSMathSum, CSSMathProduct, CSSMathMin, CSSMathMax].forEach(mathvalues);
class CSSMathNegate extends CSSMathValue {
	constructor(v) {
		if (arguments.length < 1)
			throw typeerr("Failed to construct 'CSSMathNegate': 1 argument required, but only 0 present.");
		v = cssnum(v);
		super(KEY, 'negate', [v], v._type);
	}
	get value() { return this._l[0]; }
}
class CSSMathInvert extends CSSMathValue {
	constructor(v) {
		if (arguments.length < 1)
			throw typeerr("Failed to construct 'CSSMathInvert': 1 argument required, but only 0 present.");
		v = cssnum(v);
		const t = Object.assign({}, v._type);
		for (const k of BASES)
			if (t[k])
				t[k] = -t[k];
		super(KEY, 'invert', [v], t);
	}
	get value() { return this._l[0]; }
}
class CSSMathClamp extends CSSMathValue {
	constructor(a, b, c) {
		if (arguments.length < 3)
			throw typeerr("Failed to construct 'CSSMathClamp': 3 arguments required, but only " + arguments.length + ' present.');
		super(...mathlist('CSSMathClamp', 'clamp', [a, b, c], addtypes));
	}
	get lower() { return this._l[0]; }
	get value() { return this._l[1]; }
	get upper() { return this._l[2]; }
}

// how: 0 alone, 1 within another, 2 where no parentheses are wanted
function mathtext(v, how) {
	if (!(v instanceof CSSMathValue))
		return v.toString();
	const open = how === 1 ? '(' : how === 2 ? '' : 'calc(', shut = how === 2 ? '' : ')';
	switch (v._op) {
	case 'min': case 'max': case 'clamp':
		return v._op + '(' + v._l.map((x) => mathtext(x, 2)).join(', ') + ')';
	case 'sum':
		return open + v._l.map((x, k) => k === 0 ? mathtext(x, 1) : x._op === 'negate' ? ' - ' + mathtext(x._l[0], 1) : ' + ' + mathtext(x, 1)).join('') + shut;
	case 'negate':
		return open + '-' + mathtext(v._l[0], 1) + shut;
	case 'product':
		return open + v._l.map((x, k) => k === 0 ? mathtext(x, 1) : x._op === 'invert' ? ' / ' + mathtext(x._l[0], 1) : ' * ' + mathtext(x, 1)).join('') + shut;
	case 'invert':
		return open + '1 / ' + mathtext(v._l[0], 1) + shut;
	}
}
const isunit = (v) => v instanceof CSSUnitValue;
const negated = (v) => v instanceof CSSMathNegate ? v._l[0] : isunit(v) ? new CSSUnitValue(-v._v, v._u) : new CSSMathNegate(v);
function inverted(v) {
	if (v instanceof CSSMathInvert)
		return v._l[0];
	if (isunit(v) && v._u === 'number') {
		if (v._v === 0)
			throw new RangeError("Failed to execute 'div' on 'CSSNumericValue': Can't divide by zero");
		return new CSSUnitValue(1 / v._v, 'number');
	}
	return new CSSMathInvert(v);
}
const alike = (l) => l.every((v) => isunit(v) && v._u === l[0]._u);
function numsum(l) {
	l = l.flatMap((v) => v instanceof CSSMathSum ? v._l : [v]);
	if (alike(l))
		return new CSSUnitValue(l.reduce((a, v) => a + v._v, 0), l[0]._u);
	return new CSSMathSum(...l);
}
function numproduct(l) {
	l = l.flatMap((v) => v instanceof CSSMathProduct ? v._l : [v]);
	if (l.every(isunit)) {
		const u = l.filter((v) => v._u !== 'number');
		if (u.length <= 1)
			return new CSSUnitValue(l.reduce((a, v) => a * v._v, 1), u.length ? u[0]._u : 'number');
	}
	return new CSSMathProduct(...l);
}
function numpick(C, l, f) {
	l = l.flatMap((v) => v instanceof C ? v._l : [v]);
	if (alike(l))
		return new CSSUnitValue(f(...l.map((v) => v._v)), l[0]._u);
	return new C(...l);
}
function numequal(a, b) {
	if (isunit(a) || isunit(b))
		return isunit(a) && isunit(b) && a._u === b._u && a._v === b._v;
	return a._op === b._op && a._l.length === b._l.length && a._l.every((v, k) => numequal(v, b._l[k]));
}

// a value as a sum of [number, {unit: power}] (Typed OM §4.2), null if it is none
function sumvalue(v) {
	if (isunit(v)) {
		const [, u, f] = UNITS.get(v._u);
		return [[v._v * f, u === 'number' ? {} : {[u]: 1}]];
	}
	const key = (m) => Object.keys(m).sort().map((k) => k + m[k]).join();
	switch (v._op) {
	case 'sum': {
		const r = [];
		for (const x of v._l) {
			const s = sumvalue(x);
			if (!s)
				return null;
			for (const [n, m] of s) {
				const same = r.find((y) => key(y[1]) === key(m));
				if (same)
					same[0] += n;
				else
					r.push([n, m]);
			}
		}
		return r;
	}
	case 'negate': {
		const s = sumvalue(v._l[0]);
		return s && s.map(([n, m]) => [-n, m]);
	}
	case 'product': {
		let r = [[1, {}]];
		for (const x of v._l) {
			const s = sumvalue(x);
			if (!s)
				return null;
			r = r.flatMap(([a, m]) => s.map(([b, q]) => {
				const w = Object.assign({}, m);
				for (const u in q)
					if (!(w[u] = (w[u] || 0) + q[u]))
						delete w[u];
				return [a * b, w];
			}));
		}
		return r;
	}
	case 'invert': {
		const s = sumvalue(v._l[0]);
		if (!s || s.length > 1)
			return null;
		return [[1 / s[0][0], Object.fromEntries(Object.entries(s[0][1]).map(([u, p]) => [u, -p]))]];
	}
	}
	const l = v._l.map(sumvalue);
	if (l.some((s) => !s || s.length > 1) || l.some((s) => key(s[0][1]) !== key(l[0][0][1])))
		return null;
	const n = l.map((s) => s[0][0]);
	return [[v._op === 'min' ? Math.min(...n) : v._op === 'max' ? Math.max(...n) : Math.max(n[0], Math.min(n[1], n[2])), l[0][0][1]]];
}
function ofsum([n, m]) {	// one item of it as a value of one unit
	const u = Object.keys(m);
	return u.length === 0 ? new CSSUnitValue(n, 'number') : u.length > 1 || m[u[0]] !== 1 ? null : new CSSUnitValue(n, u[0]);
}
function converted(v, unit) {
	const a = UNITS.get(v._u), b = UNITS.get(unit);
	return a[0] !== b[0] || a[1] !== b[1] ? null : new CSSUnitValue(v._v * a[2] / b[2], unit);
}

// a number, a dimension or a math function, null if t is none
// a parsed calculation's terms, those of one unit added up (Values 4
// 10.10.1): absolute ones in their canonical unit, if not of one already
function summed(l) {
	const r = [];
	const put = (v, neg) => {
		if (v instanceof CSSMathSum)
			return v._l.forEach((x) => put(x, neg));
		if (v instanceof CSSMathNegate)
			return put(v._l[0], !neg);
		if (isunit(v)) {
			const u = unitof(lower(v.unit)), n = neg ? -v._v : v._v;
			const had = r.find((x) => x.u && x.u[1] === u[1]);
			if (had) {
				if (had.unit !== v.unit)
					(had.n *= had.u[2], had.u = [had.u[0], had.u[1], 1], had.unit = had.u[1]);
				had.n += had.unit === v.unit ? n : n * u[2];
				had.v = null;
				return;
			}
			r.push({u, unit: v.unit, n, v: neg ? new CSSMathNegate(v) : v});
		} else
			r.push({v: neg ? new CSSMathNegate(v) : v});
	};
	l.forEach((v) => put(v, false));
	const o = r.map((x) => x.v || (x.n < 0 && r.length > 1 ? new CSSMathNegate(new CSSUnitValue(-x.n, x.unit)) : new CSSUnitValue(x.n, x.unit)));
	return o.length === 1 ? o[0] : new CSSMathSum(...o);
}
// its factors: where all are numbers but one that has a unit, that so many times
function multiplied(l) {
	let n = 1, v = null;
	for (const x of l) {
		const y = x instanceof CSSMathInvert ? x._l[0] : x;
		if (y instanceof CSSMathSum && y === x && !v) {	// (a sum: each of its terms so many times)
			v = y;
			continue;
		}
		if (!isunit(y) || y !== x && y.unit !== 'number' || y.unit !== 'number' && v)
			return new CSSMathProduct(...l);
		if (y.unit !== 'number')
			v = y;
		else
			n = y === x ? n * y._v : n / y._v;
	}
	if (v instanceof CSSMathSum)
		return summed(v._l.map((x) => {
			const neg = x instanceof CSSMathNegate, y = neg ? x._l[0] : x;
			const m = isunit(y) ? y._v * (neg ? -n : n) : 0;
			return isunit(y) ? m < 0 ? new CSSMathNegate(new CSSUnitValue(-m, y.unit)) : new CSSUnitValue(m, y.unit) : new CSSMathProduct(new CSSUnitValue(n, 'number'), x);
		}));
	return v ? new CSSUnitValue(v._v * n, v.unit) : new CSSUnitValue(n, 'number');
}
function parsenumeric(t) {
	const toks = [], re = /\s*(?:([-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?)(%|[a-z]+)?|([a-z][-a-z0-9]*\()|([-+*\/(),])|(-?[a-z]+)|(\S))(\s*)/gyi;
	for (let m; re.lastIndex < t.length && (m = re.exec(t)) !== null;) {
		if (m[6] !== undefined)
			return null;
		// (a sign with no blank after it, where a term may not begin, is an operator's)
		toks.push({n: m[1], u: m[2], f: m[3] && lower(m[3]), op: m[4], id: m[5] && lower(m[5]), sp: /^\s/.test(m[0]), sa: m[7] !== ''});
	}
	let k = 0;
	const bad = () => { throw toks; };
	const sum = () => {
		const l = [product()];
		while (toks[k] && (toks[k].op === '+' || toks[k].op === '-')) {
			const o = toks[k];
			if (!(o.sp || toks[k-1].sa) || !(o.sa || toks[k+1] && toks[k+1].sp))
				bad();
			k++;
			const v = product();
			l.push(o.op === '-' ? isunit(v) ? new CSSMathNegate(v) : new CSSMathNegate(v) : v);
		}
		return l.length === 1 ? l[0] : summed(l);
	};
	const product = () => {
		const l = [term()];
		while (toks[k] && (toks[k].op === '*' || toks[k].op === '/')) {
			const o = toks[k++].op, v = term();
			l.push(o === '/' ? new CSSMathInvert(v) : v);
		}
		return l.length === 1 ? l[0] : multiplied(l);
	};
	const args = () => {
		const l = [];
		do {
			k++;
			l.push(sum());
		} while (toks[k] && toks[k].op === ',');
		if (!toks[k] || toks[k++].op !== ')')
			bad();
		return l;
	};
	const term = () => {
		const x = toks[k];
		if (!x)
			bad();
		if (x.n !== undefined) {
			const u = x.u === undefined ? 'number' : x.u === '%' ? 'percent' : UNITNAMES.get(lower(x.u));
			if (u === undefined || x.u !== undefined && u === 'number' || x.u !== undefined && x.u !== '%' && u === 'percent')
				bad();
			k++;
			return new CSSUnitValue(+x.n, u);
		}
		if (x.op === '(') {
			const l = args();
			return l.length === 1 ? l[0] : bad();
		}
		const l = x.f && ['calc(', 'min(', 'max(', 'clamp('].includes(x.f) ? args() : bad();
		if (x.f === 'min(')
			return new CSSMathMin(...l);
		if (x.f === 'max(')
			return new CSSMathMax(...l);
		if (x.f === 'clamp(')
			return l.length === 3 ? new CSSMathClamp(...l) : bad();
		return l.length === 1 ? l[0] : bad();
	};
	try {
		const f = toks[0] && toks[0].f, v = toks[0] && (toks[0].n !== undefined || f) ? term() : bad();
		if (k !== toks.length)
			return null;
		// (calc() of one value is a sum of one)
		return f === 'calc(' && isunit(v) ? new CSSMathSum(v) : v;
	} catch (e) {
		return null;
	}
}

for (const u of [...UNITS.keys()].map((u) => ({q: 'Q', hz: 'Hz', khz: 'kHz'}[u] || u)))
	if (!(u in CSS))
		CSS[u] = {[u](v) {
			if (arguments.length === 0)
				throw typeerr("Failed to execute '" + u + "' on 'CSS': 1 argument required, but only 0 present.");
			return new CSSUnitValue(v, u);
		}}[u];

// ---- transforms ----

function checked(v, base, pct, what) {
	if (!(v instanceof CSSNumericValue) || !isbase(v._type, base, pct))
		throw typeerr(what + ' must be a CSSNumericValue of type ' + base + (pct ? ' or percentage' : ''));
	return v;
}
function numberish(v, what) {
	v = cssnum(v);
	if (!isnumber(v._type))
		throw typeerr(what + ' must be a number');
	return v;
}
const mustbe = (v) => (() => v);
function inunits(v, u) { return v.to(u)._v; }
class CSSTransformComponent {
	constructor(key, is2D) {
		if (key !== KEY)
			throw typeerr('Illegal constructor');
		hidden(this, {_2d: is2D});
	}
	get is2D() { return this._2d; }
	set is2D(v) { this._2d = !!v; }
	toString() { throw typeerr('Illegal invocation'); }	// (each kind has its own)
	toMatrix() { throw typeerr('Illegal invocation'); }
}
function component(C, props) {	// its attributes: {name: check}
	for (const p in props)
		defineProperty(C.prototype, p, {
			get: getter(p, function () { return this['_' + p]; }).get,
			set: setter(p, function (v) { this['_' + p] = props[p](v, C.name + "'s " + p); }), enumerable: true, configurable: true});
}
class CSSTranslate extends CSSTransformComponent {
	constructor(x, y, z) {
		super(KEY, z === undefined);
		hidden(this, {_x: null, _y: null, _z: null});
		(this.x = x, this.y = y, this.z = z === undefined ? new CSSUnitValue(0, 'px') : z);
	}
	toString() { return this._2d ? 'translate(' + this._x + ', ' + this._y + ')' : 'translate3d(' + this._x + ', ' + this._y + ', ' + this._z + ')'; }
	toMatrix() { return new DOMMatrix().translate(inunits(this._x, 'px'), inunits(this._y, 'px'), this._2d ? 0 : inunits(this._z, 'px')); }
}
component(CSSTranslate, {x: (v, w) => checked(v, 'length', true, w), y: (v, w) => checked(v, 'length', true, w), z: (v, w) => checked(v, 'length', false, w)});
class CSSRotate extends CSSTransformComponent {
	constructor(x, y, z, a) {
		const flat = arguments.length < 4;
		if (flat && arguments.length !== 1)
			throw typeerr("Failed to construct 'CSSRotate': Valid arities are: [1, 4], but " + arguments.length + ' arguments provided.');
		super(KEY, flat);
		hidden(this, {_x: null, _y: null, _z: null, _angle: null});
		(this.x = flat ? 0 : x, this.y = flat ? 0 : y, this.z = flat ? 1 : z, this.angle = flat ? x : a);
	}
	toString() { return this._2d ? 'rotate(' + this._angle + ')' : 'rotate3d(' + this._x + ', ' + this._y + ', ' + this._z + ', ' + this._angle + ')'; }
	toMatrix() {
		const a = inunits(this._angle, 'deg');
		return this._2d ? new DOMMatrix().rotate(a) : new DOMMatrix().rotateAxisAngle(inunits(this._x, 'number'), inunits(this._y, 'number'), inunits(this._z, 'number'), a);
	}
}
component(CSSRotate, {x: numberish, y: numberish, z: numberish, angle: (v, w) => checked(v, 'angle', false, w)});
class CSSScale extends CSSTransformComponent {
	constructor(x, y, z) {
		if (arguments.length < 2)
			throw typeerr("Failed to construct 'CSSScale': 2 arguments required, but only " + arguments.length + ' present.');
		super(KEY, z === undefined);
		hidden(this, {_x: null, _y: null, _z: null});
		(this.x = x, this.y = y, this.z = z === undefined ? 1 : z);
	}
	toString() { return this._2d ? 'scale(' + this._x + ', ' + this._y + ')' : 'scale3d(' + this._x + ', ' + this._y + ', ' + this._z + ')'; }
	toMatrix() { return new DOMMatrix().scale(inunits(this._x, 'number'), inunits(this._y, 'number'), this._2d ? 1 : inunits(this._z, 'number')); }
}
component(CSSScale, {x: numberish, y: numberish, z: numberish});
const angled = (v, w) => checked(v, 'angle', false, w);
const flatonly = (C) => defineProperty(C.prototype, 'is2D', {get() { return true; }, set(v) {}, enumerable: true, configurable: true});
class CSSSkew extends CSSTransformComponent {
	constructor(ax, ay) { super(KEY, true); hidden(this, {_ax: null, _ay: null}); (this.ax = ax, this.ay = ay); }
	toString() { return 'skew(' + this._ax + (isunit(this._ay) && this._ay._v === 0 ? '' : ', ' + this._ay) + ')'; }
	toMatrix() {
		const m = new DOMMatrix();
		(m.c = Math.tan(inunits(this._ax, 'rad')), m.b = Math.tan(inunits(this._ay, 'rad')));
		return m;
	}
}
component(CSSSkew, {ax: angled, ay: angled});
class CSSSkewX extends CSSTransformComponent {
	constructor(ax) { super(KEY, true); hidden(this, {_ax: null}); this.ax = ax; }
	toString() { return 'skewX(' + this._ax + ')'; }
	toMatrix() { return new DOMMatrix().skewX(inunits(this._ax, 'deg')); }
}
component(CSSSkewX, {ax: angled});
class CSSSkewY extends CSSTransformComponent {
	constructor(ay) { super(KEY, true); hidden(this, {_ay: null}); this.ay = ay; }
	toString() { return 'skewY(' + this._ay + ')'; }
	toMatrix() { return new DOMMatrix().skewY(inunits(this._ay, 'deg')); }
}
component(CSSSkewY, {ay: angled});
class CSSPerspective extends CSSTransformComponent {
	constructor(l) { super(KEY, false); hidden(this, {_length: null}); this.length = l; }
	toString() { return 'perspective(' + (isunit(this._length) && this._length._v < 0 ? 'calc(' + this._length + ')' : this._length) + ')'; }
	toMatrix() {
		const m = new DOMMatrix([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
		if (this._length instanceof CSSKeywordValue)
			return m;
		const d = inunits(this._length, 'px');
		m.m34 = -1 / Math.max(1, d);
		return m;
	}
}
component(CSSPerspective, {length: (v, w) => {
	if (v instanceof CSSNumericValue)
		return checked(v, 'length', false, w);
	v = keywordish(v);
	if (lower(v._v) !== 'none')
		throw typeerr(w + ' must be a length or none');
	return v;
}});
defineProperty(CSSPerspective.prototype, 'is2D', {get() { return false; }, set(v) {}, enumerable: true, configurable: true});
[CSSSkew, CSSSkewX, CSSSkewY].forEach(flatonly);
class CSSMatrixComponent extends CSSTransformComponent {
	constructor(m, o = {}) {
		if (!(m instanceof DOMMatrixReadOnly))
			throw typeerr("Failed to construct 'CSSMatrixComponent': parameter 1 is not of type 'DOMMatrixReadOnly'.");
		super(KEY, o && o.is2D !== undefined ? !!o.is2D : m.is2D);
		hidden(this, {_matrix: DOMMatrix.fromMatrix(m)});
	}
	get matrix() { return this._matrix; }
	set matrix(m) { this._matrix = m; this._2d = m.is2D; }
	toString() {
		const m = this._matrix;
		return this._2d ? 'matrix(' + [m.a, m.b, m.c, m.d, m.e, m.f].map(numtext).join(', ') + ')' :
			'matrix3d(' + [...m.toFloat64Array()].map(numtext).join(', ') + ')';
	}
	toMatrix() {
		const m = this._matrix;
		return this._2d && !m.is2D ? new DOMMatrix([m.a, m.b, m.c, m.d, m.e, m.f]) : DOMMatrix.fromMatrix(m);
	}
}

// a value that is a list one may index into and set (a Proxy, as its
// indices are not properties of it)
const LISTED = {
	get(t, k, r) { return typeof k === 'string' && /^\d+$/.test(k) ? t._l[k] : Reflect.get(t, k, t); },
	has(t, k) { return typeof k === 'string' && /^\d+$/.test(k) ? +k < t._l.length : k in t; },
	set(t, k, v) {
		if (typeof k !== 'string' || !/^\d+$/.test(k))
			return Reflect.set(t, k, v, t);
		if (+k > t._l.length)
			throw new RangeError("The index provided (" + k + ') is outside the range [0, ' + t._l.length + '].');
		t._l[k] = t._item(v);
		return true;
	},
	ownKeys(t) { return [...t._l.keys()].map(String).concat(Reflect.ownKeys(t)); },
	getOwnPropertyDescriptor(t, k) {
		return typeof k === 'string' && /^\d+$/.test(k) && +k < t._l.length ? {value: t._l[k], writable: true, enumerable: true, configurable: true} :
			Reflect.getOwnPropertyDescriptor(t, k);
	},
};
class CSSTransformValue extends CSSStyleValue {
	constructor(l) {
		super(KEY);
		l = [...l];
		if (!l.length)
			throw typeerr("Failed to construct 'CSSTransformValue': CSSTransformValue must have at least one component");
		hidden(this, {_l: l.map(this._item)});
		return new Proxy(this, LISTED);
	}
	_item(c) {
		if (!(c instanceof CSSTransformComponent))
			throw typeerr("The provided value is not of type 'CSSTransformComponent'.");
		return c;
	}
	get length() { return this._l.length; }
	get is2D() { return this._l.every((c) => c.is2D); }
	toMatrix() { return this._l.reduce((m, c) => m.multiply(c.toMatrix()), new DOMMatrix()); }
	toString() { return this._l.join(' '); }
}
hidden(CSSTransformValue.prototype, LISTMETHODS);

// ---- values with a var() in them ----

class CSSVariableReferenceValue {
	constructor(v, f = null) {
		if (arguments.length === 0)
			throw typeerr("Failed to construct 'CSSVariableReferenceValue': 1 argument required, but only 0 present.");
		if (f !== null && f !== undefined && !(f instanceof CSSUnparsedValue))
			throw typeerr("Failed to construct 'CSSVariableReferenceValue': parameter 2 is not of type 'CSSUnparsedValue'.");
		hidden(this, {_v: '', _f: f || null});
		this.variable = v;
	}
	get variable() { return this._v; }
	set variable(v) {
		if (!(v = str(v)).startsWith('--') || v.length < 3)
			throw typeerr("Failed to set the 'variable' property on 'CSSVariableReferenceValue': Invalid custom property name");
		this._v = v;
	}
	get fallback() { return this._f; }
	toString() { return 'var(' + this._v + (this._f ? ',' + this._f : '') + ')'; }
}
class CSSUnparsedValue extends CSSStyleValue {
	constructor(l) {
		super(KEY);
		if (l === null || l === undefined || typeof l !== 'object' || typeof l[Symbol.iterator] !== 'function')
			throw typeerr("Failed to construct 'CSSUnparsedValue': The provided value cannot be converted to a sequence.");
		hidden(this, {_l: [...l].map(this._item)});
		return new Proxy(this, LISTED);
	}
	_item(v) { return v instanceof CSSVariableReferenceValue ? v : str(v); }
	get length() { return this._l.length; }
	toString() {
		let s = '';
		for (const v of this._l)
			s += (s !== '' && typeof v === 'string' && v !== '' && /[-\w]$/.test(s) && /^[-\w]/.test(v) ? '/**/' : '') + v;
		return s;
	}
}
hidden(CSSUnparsedValue.prototype, LISTMETHODS);
const hasvars = (t) => /(?:^|[^-\w])var\(/i.test(t);
function unparsed(t) {
	const l = [];
	let from = 0;
	for (let k = 0; k < t.length; k++) {
		const c = t[k];
		if (c === '"' || c === "'") {
			for (k++; k < t.length && t[k] !== c; k++)
				if (t[k] === '\\')
					k++;
			continue;
		}
		if (c !== '(' || !/(?:^|[^-\w])var$/i.test(t.slice(Math.max(0, k - 4), k)))
			continue;
		let e = k + 1, depth = 1, comma = -1, q = '';
		for (; e < t.length; e++) {
			const d = t[e];
			if (q) {
				if (d === '\\')
					e++;
				else if (d === q)
					q = '';
			} else if (d === '"' || d === "'")
				q = d;
			else if (d === '(')
				depth++;
			else if (d === ')') {
				if (--depth === 0)
					break;
			} else if (d === ',' && depth === 1 && comma < 0)
				comma = e;
		}
		if (k - 3 > from)
			l.push(t.slice(from, k - 3));
		const name = t.slice(k + 1, comma < 0 ? e : comma).trim();
		l.push(new CSSVariableReferenceValue(name, comma < 0 ? null : unparsed(t.slice(comma + 1, e))));
		(from = e + 1, k = e);
	}
	if (from < t.length)
		l.push(t.slice(from));
	return new CSSUnparsedValue(l);
}

// ---- a property's text as values, and back ----

const WIDE = /^(?:initial|inherit|unset|revert|revert-layer)$/i;
const LISTPROPS = /^(?:animation-(?!range)|transition-|background-(?!color|position-[xy])|mask-(?!type|border)|will-change$|scroll-timeline-|view-timeline-|box-shadow$|text-shadow$|font-family$|cursor$)/;
const IMAGEPROPS = /^(?:background-image|border-image-source|list-style-image|mask-image|mask-border-source|cursor|content|shape-outside)$/;

function commapieces(t) {
	const r = [];
	let from = 0, depth = 0, q = '';
	for (let k = 0; k < t.length; k++) {
		const c = t[k];
		if (q) {
			if (c === '\\')
				k++;
			else if (c === q)
				q = '';
		} else if (c === '"' || c === "'")
			q = c;
		else if (c === '(')
			depth++;
		else if (c === ')')
			depth--;
		else if (c === ',' && depth === 0) {
			r.push(t.slice(from, k).trim());
			from = k + 1;
		}
	}
	r.push(t.slice(from).trim());
	return r;
}
// the property's canonical text t as values
function valuesof(prop, long, t) {
	if (prop.startsWith('--')) {
		if (WIDE.test(t.trim()))
			return [new CSSKeywordValue(t.trim())];
		return [unparsed(t)];
	}
	if (hasvars(t))
		return [unparsed(t)];
	if (WIDE.test(t))
		return [new CSSKeywordValue(t)];
	if (long)
		return [new CSSStyleValue(KEY, t, prop)];
	if (LISTPROPS.test(prop) && !/^(?:will-change|transition-property|cursor|text-shadow)$/.test(prop))
		return commapieces(t).map((x) => valueof(prop, x));
	return commapieces(t).length > 1 ? [new CSSStyleValue(KEY, t, prop)] : [valueof(prop, t)];
}
// a registered custom property's computed text, of the syntax s
function typedvalues(s, t) {
	const l = /#/.test(s) ? commapieces(t) : /\+/.test(s) ? commapieces(t.replace(/\([^]*\)|\s+/g, (m) => m[0] === '(' ? m : ',')) : [t];
	return l.map((x) => /<transform-/.test(s) && transformof(x) || valueof(/<(?:image|url)>/.test(s) && /<image>/.test(s) ? 'background-image' : '--x', x));
}
function valueof(prop, t) {
	if (prop === 'transform') {
		const v = t === 'none' ? new CSSKeywordValue(t) : transformof(t);
		return v || new CSSStyleValue(KEY, t, prop);
	}
	if (/^-?[a-z_][-\w]*$/i.test(t)) {
		if (/color$/.test(prop) && lower(t) !== 'currentcolor' && lower(t) !== 'auto' || /^(?:fill|stroke)$/.test(prop) && !/^(?:none|currentcolor|context-fill|context-stroke)$/i.test(t))
			return new CSSStyleValue(KEY, t, prop);
		return new CSSKeywordValue(t);
	}
	if (IMAGEPROPS.test(prop) && /^(?:url|src|(?:-webkit-)?(?:repeating-)?(?:linear|radial|conic)-gradient|(?:-webkit-)?image-set|cross-fade|paint|image)\([^]*\)$/i.test(t)) {
		const u = /^url\("((?:[^"\\]|\\[^])*)"\)$/.exec(t);
		return new CSSImageValue(KEY, t, u ? u[1].replace(/\\([^])/g, '$1') : null);
	}
	const n = /^[-+.\d]|^(?:calc|min|max|clamp)\(/i.test(t) ? parsenumeric(t) : null;
	return n || new CSSStyleValue(KEY, t, prop);
}
function transformof(t) {
	const l = [], re = /\s*([a-z0-9]+)\(/giy;
	for (let m; re.lastIndex < t.length;) {
		if ((m = re.exec(t)) === null)
			return null;
		let e = re.lastIndex, depth = 1;
		for (; e < t.length && depth; e++)
			depth += (t[e] === '(') - (t[e] === ')');
		const f = lower(m[1]), a = commapieces(t.slice(re.lastIndex, e - 1)).map((x) => /^none$/i.test(x) ? new CSSKeywordValue('none') : parsenumeric(x));
		re.lastIndex = e;
		while (re.lastIndex < t.length && t[re.lastIndex] === ' ')
			re.lastIndex++;
		if (a.some((v) => !v))
			return null;
		const px = () => new CSSUnitValue(0, 'px'), n = (v) => new CSSUnitValue(v, 'number');
		try {
			l.push(f === 'translate' ? new CSSTranslate(a[0], a[1] || px()) : f === 'translatex' ? new CSSTranslate(a[0], px()) :
				f === 'translatey' ? new CSSTranslate(px(), a[0]) : f === 'translatez' ? new CSSTranslate(px(), px(), a[0]) :
				f === 'translate3d' ? new CSSTranslate(...a) : f === 'scale' ? new CSSScale(a[0], a[1] || a[0]) :
				f === 'scalex' ? new CSSScale(a[0], n(1)) : f === 'scaley' ? new CSSScale(n(1), a[0]) : f === 'scalez' ? new CSSScale(n(1), n(1), a[0]) :
				f === 'scale3d' ? new CSSScale(...a) : f === 'rotate' ? new CSSRotate(a[0]) :
				f === 'rotatex' ? new CSSRotate(n(1), n(0), n(0), a[0]) : f === 'rotatey' ? new CSSRotate(n(0), n(1), n(0), a[0]) :
				f === 'rotatez' ? new CSSRotate(n(0), n(0), n(1), a[0]) : f === 'rotate3d' ? new CSSRotate(...a) :
				f === 'skew' ? new CSSSkew(a[0], a[1] || new CSSUnitValue(0, 'deg')) : f === 'skewx' ? new CSSSkewX(a[0]) : f === 'skewy' ? new CSSSkewY(a[0]) :
				f === 'perspective' ? new CSSPerspective(a[0]) : f === 'matrix' || f === 'matrix3d' ? new CSSMatrixComponent(new DOMMatrixReadOnly(a.map((v) => inunits(v, 'number')))) : null);
		} catch (x) {
			return null;
		}
	}
	return l.length && l[l.length-1] ? new CSSTransformValue(l) : null;
}
function propname(p) {
	const d = cssprop(p.startsWith('--') ? p : lower(p));
	if (d === null)
		throw typeerr("Invalid propertyName: " + p);
	return d;
}
function parsestyle(p, t) {
	const d = propname(p), v = t.trim() === '' ? null : declared(d.name, t.trim());
	if (!v)
		throw typeerr("Failed to execute 'parse' on 'CSSStyleValue': The value provided ('" + t + "') could not be parsed as a '" + d.name + "'.");
	return valuesof(d.name, d.long, hasvars(t) || d.name.startsWith('--') ? t : v.text);
}

// the text by which prop takes the value v, or null
function textfor(d, v) {
	const prop = d.name;
	if (!(v instanceof CSSStyleValue)) {
		v = str(v);
		return declared(prop, v.trim()) ? v : null;
	}
	if (v._prop !== undefined && v._prop !== prop)
		return null;
	const t = v.toString();
	if (prop.startsWith('--'))	// (what is not typed only)
		return (v instanceof CSSUnparsedValue || v instanceof CSSKeywordValue && WIDE.test(v._v)) && declared(prop, t.trim()) ? t : null;
	if (d.long && !(v instanceof CSSUnparsedValue) && !(v instanceof CSSKeywordValue && WIDE.test(v._v)) && v._s === undefined)
		return null;
	if (v instanceof CSSUnparsedValue)
		return declared(prop, t.trim()) ? t : null;
	if (v instanceof CSSTransformValue)
		return prop === 'transform' && declared(prop, t) ? t : null;
	if (v instanceof CSSNumericValue) {
		let r = declared(prop, t), u = t;
		if (!r && isunit(v))
			r = declared(prop, u = 'calc(' + t + ')');
		if (!r || prop === 'transform' || /^grid-(?:row|column)-(?:start|end)$/.test(prop))
			return null;
		if (isunit(v) && v._u === 'fr' && v._v < 0 || prop === 'shape-image-threshold' && isunit(v) && v._u === 'percent')
			return null;
		// (0 is a length's text too, and no length's value)
		if (isnumber(v._type) && /^(?:calc\()?-?[\d.]+(?:px|deg|%|s)/.test(r.text))
			return null;
		return u;
	}
	return declared(prop, t) ? t : null;
}

// ---- the maps ----

const bynames = (a, b) => {
	const x = [...a], y = [...b];	// (by code point)
	for (let i = 0; i < x.length && i < y.length; i++)
		if (x[i] !== y[i])
			return x[i].codePointAt(0) - y[i].codePointAt(0);
	return x.length - y.length;
};
// what getComputedStyle has as laid out, and a computed map as computed
const USEDPROPS = /^(?:(?:margin|padding)-(?:top|right|bottom|left|(?:block|inline)-(?:start|end))|(?:inset-(?:block|inline)-(?:start|end))|top|right|bottom|left|width|height|inline-size|block-size|animation-duration)$/;
// those whose computed text says less than was computed: a percentage of
// 0, currentcolor, a number that a length came of, a keyword
const SAIDPROPS = /^(?:(?:margin|padding|inset)-|top$|right$|bottom$|left$|(?:min-|max-)?(?:width|height|inline-size|block-size)$|(?:row|column)-gap$|offset-distance$|border-(?:top|right|bottom|left)-width$|contain$|animation-timing-function$|c[xy]$|[xy]$|r[xy]?$|baseline-shift$|(?:flood-|stop-)?opacity$|scroll-padding-|shape-margin$|background-size$|column-width$)|color$/,
	SAIDDOWN = /^(?:line-height|letter-spacing|word-spacing|font-stretch|image-rendering|line-break|orphans|widows|color|caret-color|accent-color|text-indent|(?:fill|stroke)-opacity|stroke-width|stroke-dashoffset|stroke-dasharray|text-size-adjust)$/,
	NEGATIVES = /^(?:margin-|inset-|top$|right$|bottom$|left$|offset-distance$|letter-spacing$|word-spacing$|text-indent$|c[xy]$|[xy]$|baseline-shift$|stroke-dashoffset$)/;
const TWIN = new Map([['width', 'inline-size'], ['height', 'block-size'], ['top', 'block-start'], ['bottom', 'block-end'], ['left', 'inline-start'], ['right', 'inline-end']]);
function twinof(p) {	// the other name of a size or side, of text that runs across
	for (const [a, b] of TWIN) {
		if (p === a && /-/.test(b) && !/size$/.test(b))
			return 'inset-' + b;
		if (p === 'inset-' + b)
			return a;
		for (const [x, y] of [[a, b], [b, a]])
			if (p === x || p.endsWith('-' + x))
				return p.slice(0, p.length - x.length) + y;
	}
	return '';
}
function saidtext(id, p, t) {
	const down = SAIDDOWN.test(p);
	if (!down && !SAIDPROPS.test(p))
		return t;
	const s = lower(N.computed(id, '\0said' + (down ? 'i ' : ' ') + (p + ' ' + twinof(p)).trim()).trim());
	if (/color$/.test(p))
		return s === 'currentcolor' || s === '' && /^(?:border-|column-rule-|outline-|text-decoration-|text-emphasis-)/.test(p) ? 'currentcolor' :
			p === 'caret-color' && (s === '' || s === 'auto') ? 'auto' : t;
	if (/^border-.*-width$/.test(p))
		return s === '' || s === 'medium' ? '3px' : s === 'thin' ? '1px' : s === 'thick' ? '5px' : t === '0px' && /^[\d.]+px$/.test(s) ? s : t;
	if (/^min-/.test(p) && t === '0px' && (s === '' || s === 'auto'))
		return 'auto';
	if (/^(?:contain|animation-timing-function|font-stretch|image-rendering|line-break)$/.test(p) && /^[a-z]+(?:-[a-z]+)*$/.test(s))
		return s;
	if (!/%/.test(s) && !/^(?:line-height|orphans|widows)$/.test(p))
		return t;
	let u;
	try {
		u = inunits(parsenumeric(s), /^(?:line-height|orphans|widows)$/.test(p) ? 'number' : 'percent');
	} catch (x) {
		return t;	// (a length, or one with a percentage in it)
	}
	if (p === 'line-height')
		return String(Math.max(0, u));
	if (p === 'orphans' || p === 'widows')
		return String(Math.max(1, Math.round(u)));
	if (/opacity$/.test(p))
		return String(Math.min(1, Math.max(0, u / 100)));
	return (NEGATIVES.test(p) ? u : Math.max(0, u)) + '%';
}
// those Typed OM has no type for, as computed; and as declared too
const UNTYPED = /^(?:border-image-(?:outset|slice|width|repeat)|border-(?:top|bottom)-(?:left|right)-radius|column-rule-(?:style|width)|scroll-snap-align)$/,
	UNTYPEDS = /^(?:column-rule-width|grid-(?:row|column)-(?:start|end)|font-family|vertical-align|transition-property|will-change)$/;
class StylePropertyMapReadOnly {
	constructor(key, style, computed) {
		if (key !== KEY)
			throw typeerr('Illegal constructor');
		hidden(this, {_style: style, _computed: computed || 0});	// asked each time for the declarations
	}
	_customs() { return this._computed && (validstyles(this._computed), 1) ? N.computed(this._computed, '\u0000customs').split(' ').filter((x) => x) : []; }
	_text(d) {
		if (this._computed && (SAIDPROPS.test(d.name) || SAIDDOWN.test(d.name)))
			validstyles(this._computed);
		const t = this._text1(d);
		return this._computed ? saidtext(this._computed, d.name, t) : t;
	}
	_text1(d) {
		return this._computed && d.name === 'transform' && N.computed(this._computed, '\0transform') ||
			this._computed && USEDPROPS.test(d.name) && (validstyles(this._computed), N.computed(this._computed, '\0asis ' + d.name)) || this._style().getPropertyValue(d.name);
	}
	get(p) { return this.getAll(p)[0]; }
	getAll(p) {
		const d = propname(str(p)), t = this._text(d);
		if (t !== '' && this._computed && d.name.startsWith('--')) {
			const s = N.computed(1, '\u0000regsyntax ' + d.name);
			if (s !== '' && s !== '*')
				return typedvalues(s, t);
		}
		if (t === '')
			return [];
		const was = this._sets && this._sets[d.name];	// (as it was given: 3% of an opacity, a font-stretch by its name)
		if (was && was[0] === t)
			return [was[1]];
		if ((this._computed && UNTYPED.test(d.name) || UNTYPEDS.test(d.name)) && !WIDE.test(t) && !hasvars(t) && (this._computed || d.name !== 'column-rule-width' || !/^calc\(/.test(t)) && (t !== 'auto' || !UNTYPEDS.test(d.name)) && (t !== 'none' || d.name !== 'transition-property'))
			return [new CSSStyleValue(KEY, t, d.name)];
		return valuesof(d.name, d.long, /^(?:background|mask|-webkit-mask)-size$/.test(d.name) && t.indexOf(',') < 0 ? t.replace(/^(\S+) auto$/, '$1') : t);
	}
	has(p) { return this.getAll(p).length > 0; }
	get size() { return this._names().length; }
	_names() {
		if (!this._computed)
			return [...this._style()];	// (in the order they were declared)
		const l = [...this._style()].sort(), own = [], webkit = [], rest = [];	// (the sort's own order: by code units)
		for (const n of l)
			(n[0] !== '-' ? rest : n[1] === '-' ? own : webkit).push(n);
		if (/[\ud800-\udfff]/.test(own.join('')))
			own.sort(bynames);
		return [...rest, ...webkit, ...own];
	}
	*entries() { for (const n of this._names()) yield [n, this.getAll(n)]; }
	*keys() { yield* this._names(); }
	*values() { for (const n of this._names()) yield this.getAll(n); }
	[Symbol.iterator]() { return this.entries(); }
	forEach(f, t = undefined) { for (const [n, v] of this.entries()) f.call(t, v, n, this); }
}
class StylePropertyMap extends StylePropertyMapReadOnly {
	set(p, ...l) {
		const d = propname(str(p));
		if (!l.length || l.length > 1 && (d.long || d.name.startsWith('--') || !LISTPROPS.test(d.name)))
			throw typeerr("Failed to execute 'set' on 'StylePropertyMap': Invalid type for property");
		const t = l.map((v) => textfor(d, v));
		if (t.includes(null) || l.length > 1 && (t.some((x) => hasvars(x) || WIDE.test(x.trim())) || l.some((v) => v instanceof CSSUnparsedValue)))
			throw typeerr("Failed to execute 'set' on 'StylePropertyMap': Invalid type for property");
		this._style().setProperty(d.name, t.join(', '));
		if (l.length === 1 && (l[0] instanceof CSSUnitValue || l[0] instanceof CSSNumericValue && isnumber(l[0]._type) || l[0] instanceof CSSKeywordValue && !WIDE.test(l[0]._v)) && t[0] === l[0].toString())
			(this._sets || (hidden(this, {_sets: {}}), this._sets))[d.name] = [this._style().getPropertyValue(d.name), l[0]];
	}
	append(p, ...l) {
		const d = propname(str(p));
		if (!l.length && !d.long && LISTPROPS.test(d.name))
			return;
		if (/^(?:backdrop-)?filter$/.test(d.name) && l.length) {	// (a list with blanks between)
			const t = l.map((v) => textfor(d, v)), was = this._text(d);
			if (t.includes(null) || [was, ...t].some((x) => hasvars(x) || WIDE.test(x.trim()) || x.trim() === 'none'))
				throw typeerr("Failed to execute 'append' on 'StylePropertyMap': Invalid type for property");
			this._style().setProperty(d.name, [...was === '' ? [] : [was], ...t].join(' '));
			return;
		}
		if (d.long || d.name.startsWith('--') || !LISTPROPS.test(d.name) || !l.length)
			throw typeerr("Failed to execute 'append' on 'StylePropertyMap': Property does not support multiple values");
		const t = l.map((v) => textfor(d, v)), was = this._text(d);
		if (t.includes(null) || [was, ...t].some((x) => hasvars(x) || WIDE.test(x.trim())) || l.some((v) => v instanceof CSSUnparsedValue))
			throw typeerr("Failed to execute 'append' on 'StylePropertyMap': Invalid type for property");
		this._style().setProperty(d.name, [...was === '' ? [] : [was], ...t].join(', '));
	}
	delete(p) { this._style().removeProperty(propname(str(p)).name); }
	clear() { this._style().cssText = ''; }
}
const STYLEMAPS = new WeakMap(), COMPUTEDMAPS = new WeakMap();
defineProperty(StylePropertyMapReadOnly.prototype, Symbol.iterator, {value: StylePropertyMapReadOnly.prototype.entries, writable: true, configurable: true});
globals({CSSStyleValue, CSSImageValue, CSSKeywordValue, CSSNumericValue, CSSUnitValue, CSSNumericArray, StylePropertyMapReadOnly, StylePropertyMap,
	CSSMathValue, CSSMathSum, CSSMathProduct, CSSMathNegate, CSSMathInvert, CSSMathMin, CSSMathMax, CSSMathClamp, CSSTransformComponent, CSSTransformValue,
	CSSTranslate, CSSRotate, CSSScale, CSSSkew, CSSSkewX, CSSSkewY, CSSPerspective, CSSMatrixComponent, CSSVariableReferenceValue, CSSUnparsedValue});
const NEEDS = new Map([[CSSKeywordValue, 1], [CSSUnitValue, 2], [CSSMathNegate, 1], [CSSMathInvert, 1], [CSSMathClamp, 3], [CSSTransformValue, 1], [CSSTranslate, 2], [CSSRotate, 1],
	[CSSScale, 2], [CSSSkew, 2], [CSSSkewX, 1], [CSSSkewY, 1], [CSSPerspective, 1], [CSSMatrixComponent, 1], [CSSVariableReferenceValue, 1], [CSSUnparsedValue, 1]]);
for (const C of [CSSStyleValue, CSSImageValue, CSSKeywordValue, CSSNumericValue, CSSUnitValue, CSSNumericArray, StylePropertyMapReadOnly, StylePropertyMap,
	CSSMathValue, CSSMathSum, CSSMathProduct, CSSMathNegate, CSSMathInvert, CSSMathMin, CSSMathMax, CSSMathClamp, CSSTransformComponent, CSSTransformValue,
	CSSTranslate, CSSRotate, CSSScale, CSSSkew, CSSSkewX, CSSSkewY, CSSPerspective, CSSMatrixComponent, CSSVariableReferenceValue, CSSUnparsedValue])
	strict(C, NEEDS.get(C) || 0);
hidden(Element.prototype, {computedStyleMap() {
	let m = COMPUTEDMAPS.get(this);
	if (!m)
		COMPUTEDMAPS.set(this, m = new StylePropertyMapReadOnly(KEY, () => computedstyle(idof(this), null), idof(this)));
	return m;
}});
function stylemap(o) {	// an element's style attribute's, or a rule's
	let m = STYLEMAPS.get(o);
	if (!m)
		STYLEMAPS.set(o, m = new StylePropertyMap(KEY, () => o.style));
	return m;
}
defineProperty(CSSStyleRule.prototype, 'styleMap', {get() { return stylemap(this); }, enumerable: true, configurable: true});
