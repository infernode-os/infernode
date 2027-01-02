// forms.js - what a form control's value may be, and whether it is what
// its form asks for (HTML 4.10.5, 4.10.21): part of dom.js, read in its
// function, after the controls' own classes.

const lowertype = (i) => { const t = lowascii(N.attr(i, 'type') || ''); return INPUTTYPES.has(t) ? t : 'text'; };
const DATETYPES = new Set(['date', 'month', 'week', 'time', 'datetime-local']);
const NUMTYPES = new Set([...DATETYPES, 'number', 'range']);
const TEXTTYPES = new Set(['text', 'search', 'url', 'tel', 'email', 'password']);
// how a type keeps its value (HTML 4.10.5.4)
const valuemode = (t) => t === 'file' ? 'filename' : t === 'checkbox' || t === 'radio' ? 'default/on' :
	TEXTTYPES.has(t) || NUMTYPES.has(t) || t === 'color' ? 'value' : 'default';

// ---- numbers and dates (HTML 2.3.4, 2.3.5) ----

const VALIDNUM = /^-?(\d+(\.\d+)?|\.\d+)([eE][-+]?\d+)?$/;
const DAYMS = 86400000, MAXTIME = 8.64e15;
const pad = (n, w = 2) => String(n).padStart(w, '0');
// Date.UTC takes a year under 100 for one of the last century
const utc = (y, m, d) => { const t = new Date(0); t.setUTCFullYear(y, m, d); return t.getTime(); };
const isoweekday = (t) => (new Date(t).getUTCDay() + 6) % 7;	// Monday 0
const weekone = (y) => { const t = utc(y, 0, 4); return t - isoweekday(t) * DAYMS; };
const weeksin = (y) => Math.round((weekone(y + 1) - weekone(y)) / (7 * DAYMS));

function parseday(s) {
	const m = /^(\d{4,})-(\d\d)-(\d\d)$/.exec(s);
	if (!m || +m[1] < 1 || +m[2] < 1 || +m[2] > 12 || +m[3] < 1)
		return null;
	const t = utc(+m[1], m[2] - 1, +m[3]);
	return t <= MAXTIME && new Date(t).getUTCDate() === +m[3] ? t : null;
}
function parsetime(s) {
	const m = /^(\d\d):(\d\d)(?::(\d\d)(?:\.(\d{1,3}))?)?$/.exec(s);
	if (!m || +m[1] > 23 || +m[2] > 59 || +(m[3] || 0) > 59)
		return null;
	return ((+m[1] * 60 + +m[2]) * 60 + +(m[3] || 0)) * 1000 + +(m[4] || '0').padEnd(3, '0');
}
// a value as the number its type counts in: ms, or months; null: none
function tonumber(t, s) {
	let m;
	switch (t) {
	case 'number': case 'range':
		return VALIDNUM.test(s) && isFinite(+s) ? +s : null;
	case 'date':
		return parseday(s);
	case 'month':
		m = /^(\d{4,})-(\d\d)$/.exec(s);
		return m && +m[1] >= 1 && +m[2] >= 1 && +m[2] <= 12 && utc(+m[1], m[2] - 1, 1) <= MAXTIME ? (m[1] - 1970) * 12 + (m[2] - 1) : null;
	case 'week':
		m = /^(\d{4,})-W(\d\d)$/.exec(s);
		if (!m || +m[1] < 1 || +m[2] < 1 || !(weekone(+m[1]) <= MAXTIME) || +m[2] > weeksin(+m[1]))
			return null;
		return weekone(+m[1]) + (m[2] - 1) * 7 * DAYMS;
	case 'time':
		return parsetime(s);
	case 'datetime-local':
		m = /^(.*)[T ](.*)$/.exec(s);
		if (!m)
			return null;
		const d = parseday(m[1]), h = parsetime(m[2]);
		return d === null || h === null || d + h > MAXTIME ? null : d + h;
	}
	return null;
}
const daytext = (t) => { const d = new Date(t); return `${pad(d.getUTCFullYear(), 4)}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())}`; };
function timetext(t) {
	t = ((t % DAYMS) + DAYMS) % DAYMS;
	const s = Math.floor(t / 1000) % 60, ms = t % 1000;
	return pad(Math.floor(t / 3600000)) + ':' + pad(Math.floor(t / 60000) % 60) +
		(s || ms ? ':' + pad(s) + (ms ? ('.' + pad(ms, 3)).replace(/0+$/, '') : '') : '');
}
// and back; '' for what is none of the type's
function fromnumber(t, v) {
	switch (t) {
	case 'number': case 'range':
		return String(v);
	case 'date':
		return v < utc(1, 0, 1) || v > MAXTIME ? '' : daytext(v);
	case 'month':
		v = Math.floor(v);
		return v < -1969 * 12 ? '' : pad(1970 + Math.floor(v / 12), 4) + '-' + pad(((v % 12) + 12) % 12 + 1);
	case 'week': {
		const thu = Math.floor(v / DAYMS) * DAYMS + (3 - isoweekday(v)) * DAYMS, y = new Date(thu).getUTCFullYear();
		return y < 1 ? '' : pad(y, 4) + '-W' + pad(Math.floor((thu - utc(y, 0, 1)) / (7 * DAYMS)) + 1);
	}
	case 'time':
		return timetext(v);
	case 'datetime-local':
		return v < utc(1, 0, 1) || v > MAXTIME ? '' : daytext(v) + 'T' + timetext(v);
	}
	return '';
}

// a type's default step, what one step counts, and the step it starts from
const STEPS = {number: [1, 1, 0], range: [1, 1, 0], date: [1, DAYMS, 0], month: [1, 1, 0], week: [1, 7 * DAYMS, -3 * DAYMS],
	time: [60, 1000, 0], 'datetime-local': [60, 1000, 0]};
function stepof(i, t) {	// null: any
	const [def, scale] = STEPS[t], s = N.attr(i, 'step');
	if (s === null)
		return def * scale;
	if (/^any$/i.test(s))
		return null;
	let v = VALIDNUM.test(s) ? +s : NaN;
	if (t === 'date' || t === 'month' || t === 'week')
		v = Math.max(1, Math.round(v));
	return v > 0 && isFinite(v) ? v * scale : def * scale;
}
function limitof(i, t, name) {
	const v = tonumber(t, N.attr(i, name) || '');
	return v !== null ? v : t !== 'range' ? null : name === 'min' ? 0 : 100;
}
function stepbase(i, t) {
	let v = tonumber(t, N.attr(i, 'min') || '');
	if (v === null)
		v = tonumber(t, attrof(i, 'value') || '');
	return v !== null ? v : STEPS[t][2];
}
// whether v is a whole number of steps from base, as near as doubles are
const DEC = /^(-?)(\d+)(?:\.(\d+))?(?:e([-+]\d+))?$/;
function onstep(v, base, step) {
	// as they are written: a step may be finer than the numbers are kept
	const l = [v, base, step].map((x) => DEC.exec(String(x))), d = l.map((m) => m ? (m[3] || '').length - (m[4] || 0) : 99), most = Math.max(0, ...d);
	if (most < 99) {
		const [a, b, c] = l.map((m, k) => BigInt(m[1] + m[2] + (m[3] || '')) * 10n ** BigInt(most - d[k]));
		if ((a - b) % c === 0n)
			return true;
		if (Math.max(Math.abs(v), Math.abs(base)) / step * 4.5e-16 > 1e-3)
			return false;
	}
	const n = Math.abs(v - base) / step, r = Math.abs(n - Math.round(n));
	return r === 0 || r < Math.max(Math.abs(v), Math.abs(base), 1e-300) / step * 4.5e-16 || n < 2 ** 53 && r < 1e-9 && r / Math.max(n, 1) < 1e-13;
}
const decimals = (v) => { const m = /(?:\.(\d+))?(?:e([-+]\d+))?$/.exec(String(v)); return Math.max(0, (m[1] || '').length - (m[2] || 0)); };
const tidy = (v, ...by) => { const d = Math.max(...by.map(decimals)); return d < 20 ? +v.toFixed(d) : v; };

// ---- what a value of a type is made to be (its sanitization algorithm) ----

const HEXCOLOUR = /^#[0-9a-f]{6}$/i;
function sanitize(i, t, v) {
	switch (t) {
	case 'text': case 'search': case 'tel': case 'password':
		return /[\r\n]/.test(v) ? v.replace(/[\r\n]+/g, '') : v;
	case 'url':
		return v.replace(/[\r\n]+/g, '').replace(/^[ \t\f]+|[ \t\f]+$/g, '');
	case 'email':
		v = v.replace(/[\r\n]+/g, '');
		return N.attr(i, 'multiple') !== null ? v.split(',').map((s) => asciihost(s.replace(/^[ \t\f]+|[ \t\f]+$/g, ''))).join(',') :
			asciihost(v.replace(/^[ \t\f]+|[ \t\f]+$/g, ''));
	case 'datetime-local': {
		const n = tonumber(t, v);
		return n === null ? '' : fromnumber(t, n);
	}
	case 'number': case 'date': case 'month': case 'week': case 'time':
		return tonumber(t, v) === null ? '' : v;
	case 'range': {
		const lo = limitof(i, t, 'min'), hi = limitof(i, t, 'max');
		let n = tonumber(t, v);
		const given = n !== null;
		if (!given)
			n = hi < lo ? lo : lo + (hi - lo) / 2;
		const was = n;
		if (n > hi)
			n = hi;
		if (n < lo)
			n = lo;
		const step = stepof(i, t), base = stepbase(i, t);
		if (step !== null && hi >= lo && !onstep(n, base, step)) {
			let r = base + Math.floor((n - base) / step + 0.5) * step;
			if (r > hi)
				r -= step;
			if (r < lo)
				r += step;
			if (r >= lo && r <= hi)
				n = tidy(r, base, step);
		}
		return given && n === was ? v : String(n);
	}
	case 'color':
		return colourvalue(i, v);
	}
	return v;
}

// (its colour space and alpha: HTML 4.10.5.1.14)
function colourvalue(i, v) {
	const alpha = N.attr(i, 'alpha') !== null, p3 = /^display-p3$/i.test(N.attr(i, 'colorspace') || '');
	if (!alpha && !p3 && HEXCOLOUR.test(v))
		return v.toLowerCase();
	const c = ccolour(i, v.trim()) || [0, 0, 0, 255], a = alpha ? c[3] : 255;
	if (!alpha && !p3)
		return chex(c.slice(0, 3));
	let rgb = c.slice(0, 3).map((x) => x / 255);
	if (p3) {
		const l = rgb.map((x) => x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4);
		rgb = [[0.8224619687, 0.1775380313, 0], [0.0331941989, 0.9668058011, 0], [0.0170826307, 0.0723974407, 0.9105199286]]
			.map((m) => m[0] * l[0] + m[1] * l[1] + m[2] * l[2])
			.map((x) => x <= 0.0031308 ? x * 12.92 : 1.055 * x ** (1 / 2.4) - 0.055);
	}
	return `color(${p3 ? 'display-p3' : 'srgb'} ${rgb.map((x) => +x.toFixed(6)).join(' ')}${a < 255 ? ' / ' + +(a / 255).toFixed(6) : ''})`;
}

function inputvalue(i) {
	const t = lowertype(i), v = N.attr(i, 'value');
	switch (valuemode(t)) {
	case 'value':
		if (t === 'number' && TYPED.has(i) && /\d\.$/.test(v || ''))	// (as it is typed so far)
			return sanitize(i, t, v.slice(0, -1));
		return sanitize(i, t, v === null ? '' : v);
	case 'default/on':
		return v === null ? 'on' : v;
	case 'filename':
		if (typeof W[i] === 'object' && CHOSEN.has(W[i])) {	// (files a script gave it)
			const f = CHOSEN.get(W[i])[0];
			return f ? 'C:\\fakepath\\' + f.name : '';
		}
		return N.attr(i, WASVALUE) !== null && v ? 'C:\\fakepath\\' + v.replace(/^.*[\/\\]/, '') : '';
	}
	return v === null ? '' : v;
}
const WASVALUE = '\u0000was-value';

defineProperty(HTMLInputElement.prototype, 'value', {
	get() { return inputvalue(idof(this)); },
	set(v) {
		const i = idof(this), t = lowertype(i);
		v = v === null ? '' : str(v);
		switch (valuemode(t)) {
		case 'value': {
			const old = inputvalue(i);
			setstate(i, 'value', v = sanitize(i, t, v));
			if (v !== old)
				fieldset(i), ctlsel.set(i, [v.length, v.length, 'none']);
			return;
		}
		case 'filename':
			if (v !== '')
				throw domerr('InvalidStateError', "Failed to set the 'value' property on 'HTMLInputElement': This input element accepts a filename, which may only be programmatically set to the empty string.");
			unmark(i, 'value');
			return;
		}
		setattr(i, 'value', v);
	}, enumerable: true, configurable: true});

// its type is another (attrchanged): what it holds goes with it
function typechanged(i, was, now) {
	const type = (v) => INPUTTYPES.has(v = lowascii(v || '')) ? v : 'text';
	const a = type(was), b = type(now), from = valuemode(a), to = valuemode(b);
	if (a === b)
		return;
	valuesgone(i);
	const marked = N.attr(i, WASVALUE) !== null;
	if (from === 'value' && to !== 'value' && to !== 'filename') {
		const v = N.attr(i, 'value');
		if (marked) {
			N.delattr(i, WASVALUE);
			if (!v) {
				N.setattr(i, WASVALUE, '');
				unmark(i, 'value');
			}
		}
	} else if (to === 'filename' && marked)
		unmark(i, 'value');
	else if (to === 'value' && marked)
		N.setattr(i, 'value', sanitize(i, b, N.attr(i, 'value') || ''));
	else if (from === 'filename' && marked)
		unmark(i, 'value');
	const texty = (t) => TEXTTYPES.has(t) && t !== 'email';
	if (texty(b) && !texty(a))
		ctlsel.set(i, [0, 0, 'none']);
}

const applies = (t, what) => {
	if (!what.has(t))
		throw domerr('InvalidStateError', "This input element does not support that ('" + t + "').");
};
const DATEVALUED = new Set(['date', 'month', 'week', 'time']);
defineProperty(HTMLInputElement.prototype, 'valueAsNumber', {
	get() {
		const i = idof(this), t = lowertype(i), v = NUMTYPES.has(t) ? tonumber(t, inputvalue(i)) : null;
		return v === null ? NaN : v;
	},
	set(v) {
		const i = idof(this), t = lowertype(i);
		v = +v;
		if (v === Infinity || v === -Infinity)
			throw new TypeError("Failed to set the 'valueAsNumber' property on 'HTMLInputElement': The value provided is infinite.");
		applies(t, NUMTYPES);
		this.value = v !== v ? '' : fromnumber(t, v);
	}, enumerable: true, configurable: true});
defineProperty(HTMLInputElement.prototype, 'valueAsDate', {
	get() {
		const i = idof(this), t = lowertype(i), v = DATEVALUED.has(t) ? tonumber(t, inputvalue(i)) : null;
		return v === null ? null : new Date(t === 'month' ? utc(1970 + Math.floor(v / 12), ((v % 12) + 12) % 12, 1) : v);
	},
	set(v) {
		const i = idof(this), t = lowertype(i);
		if (v !== null && !(v instanceof Date))
			throw new TypeError("Failed to set the 'valueAsDate' property on 'HTMLInputElement': The provided value is not a Date.");
		applies(t, DATEVALUED);
		if (v === null || v.getTime() !== v.getTime())
			this.value = '';
		else
			this.value = fromnumber(t, t === 'month' ? (v.getUTCFullYear() - 1970) * 12 + v.getUTCMonth() : v.getTime());
	}, enumerable: true, configurable: true});

function stepby(el, n) {
	const i = idof(el), t = lowertype(i);
	applies(t, NUMTYPES);
	const step = stepof(i, t);
	if (step === null)
		throw domerr('InvalidStateError', "This form element does not have an allowed value step.");
	const lo = limitof(i, t, 'min'), hi = limitof(i, t, 'max'), base = stepbase(i, t);
	if (lo !== null && hi !== null && (lo > hi || base + Math.ceil((lo - base) / step) * step > hi))
		return;
	let v = tonumber(t, inputvalue(i));
	const none = v === null;
	if (none)
		v = 0;
	const was = v;
	if (!onstep(v, base, step)) {
		if (n !== 0)
			v = n > 0 ? base + Math.ceil((v - base) / step) * step : base + Math.floor((v - base) / step) * step;
		n = Math.trunc(n);
		v += (n - Math.sign(n)) * step;
	} else
		v += n * step;
	if (lo !== null && v < lo)
		v = base + Math.ceil((lo - base) / step - 1e-12) * step;
	if (hi !== null && v > hi)
		v = base + Math.floor((hi - base) / step + 1e-12) * step;
	if (!none && (n > 0 && v < was || n < 0 && v > was))
		return;
	el.value = fromnumber(t, tidy(v, base, step));
}
shownin(HTMLInputElement.prototype, {
	stepUp(n = 1) { stepby(this, n | 0); },
	stepDown(n = 1) { stepby(this, -(n | 0)); },
});
const LISTTYPES = new Set([...TEXTTYPES, ...NUMTYPES, 'color']);
LISTTYPES.delete('password');
defineProperty(HTMLInputElement.prototype, 'list', {get() {
	const i = idof(this), l = N.attr(i, 'list');
	const e = l && LISTTYPES.has(lowertype(i)) ? N.descendants(treeroot(i), 'id', l) : 0;
	return e && N.name(e) === 'datalist' && N.ns(e) === 0 ? wrap(e) : null;
}, enumerable: true, configurable: true});

// ---- whether it is what is asked for ----

class ValidityState {
	constructor(key, i) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_i: i});
	}
	get valid() { return faults(this._i).length === 0; }
}
globals({ValidityState});
const FAULTS = ['valueMissing', 'typeMismatch', 'patternMismatch', 'tooLong', 'tooShort', 'rangeUnderflow', 'rangeOverflow',
	'stepMismatch', 'badInput', 'customError'];
for (const f of FAULTS)
	defineProperty(ValidityState.prototype, f, {get() { return faults(this._i).includes(f); }, enumerable: true, configurable: true});
defineProperty(ValidityState.prototype, 'valid', {enumerable: true});

const CUSTOMS = new Map();	// setCustomValidity's messages, by node
const VALIDITIES = new WeakMap();
const EMAIL = /^[a-zA-Z0-9.!#$%&'*+\/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$/;
const FORPATTERN = new Set(TEXTTYPES);
const FORREQUIRED = new Set([...TEXTTYPES, ...DATETYPES, 'number', 'checkbox', 'radio', 'file']);
const FORREADONLY = new Set([...TEXTTYPES, ...DATETYPES, 'number']);

// disabled itself, or in a fieldset that is and not in its first legend
function isdisabled(i) {
	if (N.attr(i, 'disabled') !== null)
		return true;
	for (let c = i, p = N.parent(i); p && N.kind(p) === ELEMENT; c = p, p = N.parent(p)) {
		if (N.name(p) === 'fieldset' && N.ns(p) === 0 && N.attr(p, 'disabled') !== null) {
			const first = N.children(p, true).find((x) => N.name(x) === 'legend' && N.ns(x) === 0);
			if (first !== c)
				return true;
		}
	}
	return false;
}

function barred(i) {
	const name = N.name(i);
	if (name === 'object' || name === 'fieldset' || name === 'output' || name.includes('-') && N.attr(i, 'readonly') !== null)
		return true;
	const t = name === 'input' ? lowertype(i) : name === 'button' ? buttontype(i) : '';
	if (name === 'input' && (t === 'hidden' || t === 'reset' || t === 'button') || name === 'button' && t !== 'submit')
		return true;
	if (N.attr(i, 'readonly') !== null && (name === 'textarea' || name === 'input'))
		return true;
	if (isdisabled(i))
		return true;
	for (let p = N.parent(i); p && N.kind(p) === ELEMENT; p = N.parent(p))
		if (N.name(p) === 'datalist' && N.ns(p) === 0)
			return true;
	return false;
}

const radiogroup = (i) => {
	const name = N.attr(i, 'name');
	if (!name)
		return [i];
	const form = formowner(i);
	const root = treeroot(i), all = select(root, 'input', true);
	if (N.name(root) === 'input')
		all.unshift(root);
	return all.filter((r) => lowertype(r) === 'radio' && N.attr(r, 'name') === name && formowner(r) === form);
};
// a radio button that is checked has come into a group: the others are not
function radiojoined(i) {
	// (elements in no form and no document have no group but as to what is valid)
	if (N.attr(i, 'checked') !== null && (formowner(i) || N.kind(treeroot(i)) !== ELEMENT))
		for (const r of radiogroup(i))
			if (r !== i && N.attr(r, 'checked') !== null)
				unsetstate(r, 'checked');
}
function radiosin(n) {	// (n has been put somewhere, or taken out)
	if (N.kind(n) !== ELEMENT && !isfragment(n))
		return;
	for (const r of [n, ...N.descendants(n, 'name', 'input')].reverse())
		if (N.name(r) === 'input' && N.ns(r) === 0 && lowertype(r) === 'radio')
			radiojoined(r);
}
const PATTERNS = new Map();
function patternof(p) {
	let r = PATTERNS.get(p);
	if (r === undefined) {
		try {
			new RegExp(p, 'v');	// (as it is, first: `a)(b` is none)
			r = new RegExp('^(?:' + p + ')$', 'v');
		} catch (e) {
			r = null;
		}
		if (PATTERNS.size > 200)
			PATTERNS.clear();
		PATTERNS.set(p, r);
	}
	return r;
}

// the optgroup option o of select s is in, through what else holds it, 0 for none
function groupof(o, s) {
	for (let p = N.parent(o); p && p !== s; p = N.parent(p))
		if (N.name(p) === 'optgroup' && N.ns(p) === 0)
			return p;
	return 0;
}
function faults(i) {
	if (FACE(i))
		return INTERNALS.get(i)?._flags || [];
	const r = [], name = N.name(i);
	const required = N.attr(i, 'required') !== null;
	const mutable = !isdisabled(i) && N.attr(i, 'readonly') === null;
	if (name === 'textarea') {
		if (required && mutable && wrap(i).value === '')
			r.push('valueMissing');
	} else if (name === 'select') {
		if (required) {
			const el = wrap(i), os = optsin(i), on = os.filter((o) => wrap(o).selected);
			// (a list of one row whose first option is empty has it for a label, HTML 4.10.7)
			const label = !el.multiple && el.size <= 1 && os.length && !groupof(os[0], i) && wrap(os[0]).value === '' ? os[0] : 0;
			if (on.length === 0 && (el.multiple || el.size > 1 || !os.length || os[0] === label) || on.length > 0 && on.every((o) => o === label))
				r.push('valueMissing');
		}
	} else if (name === 'input') {
		const t = lowertype(i), mode = valuemode(t), v = inputvalue(i);
		if (t === 'radio') {
			const g = N.attr(i, 'name') === '' ? [] : radiogroup(i);
			if (g.some((x) => N.attr(x, 'required') !== null) && !g.some((x) => N.attr(x, 'checked') !== null))
				r.push('valueMissing');
		} else if (required && FORREQUIRED.has(t)) {
			if (t === 'checkbox' ? N.attr(i, 'checked') === null : v === '' && (mutable || t === 'file'))
				r.push('valueMissing');
		}
		if (mode === 'value' && v !== '') {
			const many = t === 'email' && N.attr(i, 'multiple') !== null ? v.split(',') : [v];
			if (t === 'email' && many.some((x) => !EMAIL.test(asciihost(x))))
				r.push('typeMismatch');
			else if (t === 'url' && !URL.canParse(v))
				r.push('typeMismatch');
			const p = FORPATTERN.has(t) ? N.attr(i, 'pattern') : null, re = p !== null && patternof(p);
			if (re && many.some((x) => !re.test(x)))
				r.push('patternMismatch');
			if (NUMTYPES.has(t)) {
				const n = tonumber(t, v), lo = limitof(i, t, 'min'), hi = limitof(i, t, 'max'), step = stepof(i, t);
				if (t === 'time' && lo !== null && hi !== null && hi < lo) {	// (round midnight)
					if (n > hi && n < lo)
						r.push('rangeUnderflow', 'rangeOverflow');
				} else {
					if (lo !== null && n < lo)
						r.push('rangeUnderflow');
					if (hi !== null && n > hi)
						r.push('rangeOverflow');
				}
				if (step !== null && !onstep(n, stepbase(i, t), step))
					r.push('stepMismatch');
			}
		} else if (NUMTYPES.has(t) && N.attr(i, WASVALUE) !== null && N.attr(i, 'value'))
			r.push('badInput');	// (typed: a script's is made one of the type first)
	}
	if (EDITS.has(i)) {
		const v = wrap(i).value;
		if (v !== EDITS.get(i))
			EDITS.delete(i);	// (a script's since)
		else if (v !== '') {
			if (v.length > intattr(i, 'maxlength', 0, MAXINT))
				r.push('tooLong');
			if (v.length < intattr(i, 'minlength', 0, 0))
				r.push('tooShort');
		}
	}
	if (CUSTOMS.has(i))
		r.push('customError');
	return r;
}
// an address's host as DNS has it
function asciihost(v) {
	const k = v.lastIndexOf('@');
	if (k < 0 || !/[^\0-\x7f]/.test(v.slice(k)))
		return v;
	try {
		return v.slice(0, k + 1) + new URL('http://' + v.slice(k + 1) + '/').hostname;
	} catch (e) {
		return v;
	}
}

function faultmessage(i) {
	const f = barred(i) ? undefined : faults(i);
	if (!f || !f.length)
		return '';
	const t = N.name(i) === 'input' ? lowertype(i) : '';
	if (f.includes('customError'))
		return CUSTOMS.get(i);
	switch (f[0]) {
	case 'valueMissing':
		return t === 'checkbox' ? 'Please check this box if you want to proceed.' : t === 'radio' ? 'Please select one of these options.' :
			t === 'file' ? 'Please select a file.' : N.name(i) === 'select' ? 'Please select an item in the list.' : 'Please fill out this field.';
	case 'typeMismatch':
		return t === 'email' ? 'Please enter an email address.' : 'Please enter a URL.';
	case 'patternMismatch':
		return 'Please match the requested format.' + (N.attr(i, 'title') ? ' ' + N.attr(i, 'title') : '');
	case 'rangeUnderflow':
		return `Value must be greater than or equal to ${N.attr(i, 'min') || 0}.`;
	case 'rangeOverflow':
		return `Value must be less than or equal to ${N.attr(i, 'max') || 100}.`;
	case 'tooLong':
		return `Please shorten this text to ${intattr(i, 'maxlength', 0, 0)} characters or less (you are currently using ${wrap(i).value.length} characters).`;
	case 'tooShort':
		return `Please lengthen this text to ${intattr(i, 'minlength', 0, 0)} characters or more (you are currently using ${wrap(i).value.length} characters).`;
	case 'badInput':
		return t === 'number' ? 'Please enter a number.' : 'Please enter a valid value. The field is incomplete or has an invalid date.';
	}
	return 'Please enter a valid value.';
}

// ---- :valid, :invalid, :in-range and the like (Selectors 4 13) ----

// what each control is, said to the style engine in an attribute markup
// cannot make, before a style or a selector that asks is looked at
const VALIDSEL = /valid|-range/i;
const VALIDMARK = '\u0000valid';
const USERED = new Set();	// controls whose user has changed them, or tried to send them
let validasked = false, validgen = -1;
const EDITS = new Map();	// what its user last made it: minlength and maxlength are for that alone
function edited(i) {
	validgen = -1;
	const name = N.name(i);
	if (name === 'textarea' || name === 'input' && TEXTTYPES.has(lowertype(i)))
		EDITS.set(i, wrap(i).value);
}
function usered(i) {
	USERED.add(i);
	edited(i);
	const t = N.name(i) === 'input' ? lowertype(i) : '';
	if (t === 'radio')
		for (const r of select(treeroot(i), 'input[type=radio]', true))
			if (N.attr(r, 'name') === N.attr(i, 'name') && formowner(r) === formowner(i))
				USERED.add(r);
}
function setmark(i, m) {
	if (N.attr(i, VALIDMARK) !== m)
		N.setattr(i, VALIDMARK, m);
}
function validmarks(root) {
	const bad = new Set();
	const all = select(root, 'input,select,textarea,button,object,output', true).concat(faces(root));
	if (['input', 'select', 'textarea', 'button'].includes(N.name(root)) && N.ns(root) === 0)
		all.push(root);
	for (const c of all) {
		let m = '';
		if (!barred(c)) {
			const f = faults(c), t = N.name(c) === 'input' ? lowertype(c) : '';
			m = f.length ? 'i' : 'v';
			if (USERED.has(c))
				m += f.length ? 'I' : 'V';
			if (NUMTYPES.has(t) && (limitof(c, t, 'min') !== null || limitof(c, t, 'max') !== null))
				m += f.includes('rangeUnderflow') || f.includes('rangeOverflow') ? 'o' : 'r';
			if (f.length) {
				const o = formowner(c);
				if (o)
					bad.add(o);
				for (let p = N.parent(c); p && N.kind(p) === ELEMENT; p = N.parent(p))
					if (N.name(p) === 'fieldset')
						bad.add(p);
			}
		}
		setmark(c, m);
	}
	const holders = select(root, 'form,fieldset', true);
	if (/^(form|fieldset)$/.test(N.name(root) || ''))
		holders.push(root);
	for (const h of holders)
		setmark(h, bad.has(h) ? 'i' : 'v');
}
// before a style is asked for (i: whose; 0: what has changed is about to be shown)
function validstyles(i) {
	const g = N.gen();
	if (g === validgen)
		return;
	if (!validasked) {
		if (i)
			N.computed(i, 'display');	// (the rules are read as the page is first styled)
		if (N.computed(1, '\u0000validity') !== '1') {
			validgen = N.gen();
			return;
		}
		validasked = true;
	}
	validmarks(DOCUMENT);
	for (const r of SHADOWS)
		validmarks(idof(r));
	validgen = N.gen();
}

// asked: what is wrong is told it, and unless the page says otherwise
// (reportValidity) the user is
function checkone(i, report) {
	if (barred(i) || !faults(i).length)
		return true;
	const el = wrap(i);
	if (fire(el, 'invalid', {cancelable: true}) && report) {
		if (canfocus(i))
			el.focus();
		console.info((N.attr(i, 'name') || N.name(i)) + ': ' + faultmessage(i));
	}
	return false;
}
function checkform(form, report) {
	let bad = 0;
	const l = [];
	for (const c of formcontrols(form, 'input,select,textarea,button'))
		if (!barred(c) && faults(c).length) {
			bad++;
			if (fire(wrap(c), 'invalid', {cancelable: true}))
				l.push(c);
		}
	if (report && l.length) {
		const c = l.find((x) => canfocus(x));
		if (c)
			wrap(c).focus();
		for (const x of l)
			console.info('not sent: ' + (N.attr(x, 'name') || N.name(x)) + ': ' + faultmessage(x));
	}
	return bad === 0;
}
// a form about to be sent by its user or requestSubmit
const maysend = (form, submitter) => { for (const c of formcontrols(form, 'input,select,textarea')) USERED.add(c); return maysend0(form, submitter); };
// whether form goes: it is valid, and its submit event was not refused.
// One asked again by its own listeners meanwhile does not (HTML 4.10.21.3)
const ASKING = new Set();
function asksend(form, submitter) {
	if (ASKING.has(form) || FORMING.has(form))
		return false;
	ASKING.add(form);
	try {
		return maysend(form, submitter) && fire(wrap(form), 'submit', {bubbles: true, cancelable: true, composed: true, submitter: submitter ? wrap(submitter) : null}, SubmitEvent);
	} finally {
		ASKING.delete(form);
	}
}
const maysend0 = (form, submitter) => N.attr(form, 'novalidate') !== null || submitter && N.attr(submitter, 'formnovalidate') !== null || checkform(form, true);

for (const C of [HTMLInputElement, HTMLTextAreaElement, HTMLButtonElement, HTMLSelectElement, G.HTMLFieldSetElement, G.HTMLOutputElement, G.HTMLObjectElement]) {
	shownin(C.prototype, {
		checkValidity() { return checkone(idof(this), false); },
		reportValidity() { return checkone(idof(this), true); },
		setCustomValidity(m) {
			arity('setCustomValidity', arguments, 1);
			const i = idof(this);
			m = str(m).replace(/\r\n?/g, '\n');
			validgen = -1;
			if (m === '')
				CUSTOMS.delete(i);
			else
				CUSTOMS.set(i, m);
		},
	});
	defineProperty(C.prototype, 'willValidate', {get() { return !barred(idof(this)); }, enumerable: true, configurable: true});
	defineProperty(C.prototype, 'validationMessage', {get() { return faultmessage(idof(this)); }, enumerable: true, configurable: true});
	defineProperty(C.prototype, 'validity', {get() {
		let v = VALIDITIES.get(this);
		if (!v)
			VALIDITIES.set(this, v = new ValidityState(KEY, idof(this)));
		return v;
	}, enumerable: true, configurable: true});
	defineProperty(C.prototype, 'form', {get() { return formseen(idof(this)); }, enumerable: true, configurable: true});
}
// which of a page's elements may be labelled (HTML 4.10.2), and by what
const labelable = (i) => N.ns(i) === 0 && (['button', 'meter', 'output', 'progress', 'select', 'textarea'].includes(N.name(i)) ||
	N.name(i) === 'input' && lowertype(i) !== 'hidden' || FACE(i));
function labelled(l) {	// what label l is for, 0 for nothing
	const f = N.attr(l, 'for');
	if (f !== null) {
		const e = f === '' ? 0 : reftarget(N.descendants(treeroot(l), 'id', f));
		return e && labelable(e) ? e : 0;
	}
	for (const e of N.descendants(l, 'name', '*')) {
		const t = reftarget(e);
		if (t && labelable(t))
			return t;
	}
	return 0;
}
defineProperty(G.HTMLLabelElement.prototype, 'control', {get() { return retarget(wrap(labelled(idof(this))), this); }, enumerable: true, configurable: true});
defineProperty(G.HTMLLabelElement.prototype, 'form', {get() {
	const c = labelled(idof(this));
	return c && N.name(c) !== 'meter' && N.name(c) !== 'progress' ? retarget(wrap(formowner(c)), this) : null;
}, enumerable: true, configurable: true});
for (const name of ['HTMLInputElement', 'HTMLTextAreaElement', 'HTMLButtonElement', 'HTMLSelectElement', 'HTMLOutputElement', 'HTMLMeterElement', 'HTMLProgressElement'])
	if (G[name])
		defineProperty(G[name].prototype, 'labels', {get() {
			const i = idof(this);
			if (!labelable(i))
				return null;
			return live(this, 'labels', () => selectabout(i, 'label').filter((l) => labelled(l) === i), {C: NodeList, gen: byattrs});
		}, enumerable: true, configurable: true});

// ---- a textarea's value: its text until it is changed ----

defineProperty(HTMLTextAreaElement.prototype, 'textLength', {get() { return this.value.length; }, enumerable: true, configurable: true});
defineProperty(HTMLSelectElement.prototype, 'length', {
	get() { return optsin(idof(this)).length; },
	set(n) {
		n >>>= 0;
		const os = optsin(idof(this));
		for (let k = os.length; k > n; k--)
			wrap(os[k - 1]).remove();
		for (let k = os.length; k < n && n <= 100000; k++)
			this.appendChild(htmlel('option'));
	}, enumerable: true, configurable: true});

// ---- <selectedcontent>: a copy of what its select's chosen option holds (HTML 4.10.11) ----

let mirrors = false;	// the page has such an element
const MIRRORED = new Map();	// select -> the option last copied
const MIRRORLATER = new Set();	// selects to look at once the script is done
const MIRROREDNOW = new Set();	// selectedcontents filled since the last insertion began

function selectof(n) {
	for (; n; n = N.parent(n))
		if (N.name(n) === 'select' && N.ns(n) === 0)
			return n;
	return 0;
}
// the select chosen's copy i shows: 0 if it is in an option, another of its kind or a select in a select
function mirrorof(i) {
	let s = 0;
	for (let p = N.parent(i); p; p = N.parent(p)) {
		const name = N.name(p);
		if (name === 'option' || name === 'selectedcontent')
			return 0;
		if (name === 'select') {
			if (s)
				return 0;
			s = p;
		}
	}
	return s;
}
function pickedoption(s) {
	return optsin(s).find((o) => N.attr(o, 'selected') !== null) || shownoption(s);
}
const NOTCOPIED = new Set(['script', 'frame', 'iframe', 'embed', 'object']);
function mirror(i, o) {
	const old = N.children(i, false), was = connected(i), nodes = [];
	if (o)
		for (let c = N.first(o); c; c = N.next(c))
			if (!NOTCOPIED.has(N.name(c)))
				nodes.push(clone(c, true));
	const bare = (n) => {
		for (const x of [n, ...N.descendants(n, 'name', '*')]) {	// (a host itself, with a script in its tree)
			if (x !== n && NOTCOPIED.has(N.name(x)) && N.parent(x))
				N.remove(x);
			const sr = W[x] && W[x]._shadowroot;
			if (sr instanceof ShadowRoot)
				bare(idof(sr));
		}
	};
	nodes.forEach(bare);
	N.setattr(i, '\u0000mirrored', '');
	MIRROREDNOW.add(i);
	for (const c of old) {
		watchon(i, c);
		takeout(c);
	}
	for (const n of nodes)
		putin(i, n, 0);
	if (old.length || nodes.length)
		mutated(i, 'childList', {removed: old, added: nodes});
	if (was) {
		for (const n of nodes)
			inserted(n);
		for (const c of old)
			removed(c, i, 0);
	}
}
// s's are filled again if another option is chosen than was, or there is reason to
function mirrorselect(s, anyway) {
	if (!mirrors || !s)
		return;
	const l = N.descendants(s, 'name', 'selectedcontent');
	if (!l.length)
		return;
	const o = pickedoption(s);
	if (!anyway && !MIRRORLATER.has(s) && MIRRORED.get(s) === o)
		return;
	MIRRORLATER.delete(s);
	MIRRORED.set(s, o);
	if (N.attr(s, 'multiple') !== null)
		return;
	for (const i of [...l])
		if (mirrorof(i) === s)
			mirror(i, o);
}
function mirrorlater(s, anyway) {
	if (!mirrors || !s || MIRRORLATER.has(s))
		return;
	if (!anyway && (MIRRORED.get(s) === pickedoption(s) || !N.descendants(s, 'name', 'selectedcontent').length))
		return;
	MIRRORLATER.add(s);
	queueMicrotask(() => {
		if (MIRRORLATER.delete(s))
			mirrorselect(s, true);
	});
}
function mirrorone(i) {
	const s = mirrorof(i);
	if (s && N.attr(s, 'multiple') === null) {
		const o = pickedoption(s);
		if (!MIRRORED.has(s))
			MIRRORED.set(s, o);
		mirror(i, o);
	}
}
// an option or a selectedcontent has come into the document
function mirrorin(e, name) {
	if (movedwhole)
		return;
	if (name === 'selectedcontent') {
		mirrors = true;
		mirrorselect(mirrorof(e));
		if (!MIRROREDNOW.has(e))
			mirrorone(e);
	} else
		mirrorselect(selectof(N.parent(e)));
}
// an attribute that can choose another option has changed
function optionattr(i, name, v) {
	const s = selectof(i);
	if (!s)
		return;
	N.attr(s, '\u0000none') !== null && N.delattr(s, '\u0000none');
	if (name === 'multiple' && v === null)	// the first of those chosen is left
		for (const o of optsin(s).filter((o) => N.attr(o, 'selected') !== null).slice(1))
			unsetstate(o, 'selected');
	if (name === 'selected' && v !== null && N.attr(i, 'selected') !== null)
		oneselected(s, i);
	mirrorselect(s, name === 'multiple' && v === null && N.attr(s, 'multiple') === null);
}
// n is about to go: the option shown as chosen with none said to be goes as a chosen one
function optionout(n) {
	if (N.kind(n) !== ELEMENT || N.name(n) !== 'option' && !N.first(n))
		return;
	const p = N.parent(n);
	if (!p || N.name(p) !== 'select' && N.name(p) !== 'optgroup' && N.name(n) !== 'option')
		return;
	const s = selectof(p), o = s && shownoption(s);
	for (let x = o; x && x !== s; x = N.parent(x))
		if (x === n) {
			setstate(o, 'selected', '');
			return;
		}
}
// n has gone from p
function mirrorout(n, p) {
	if (N.kind(n) !== ELEMENT)
		return;
	const s = selectof(p);
	if (s && (N.name(n) === 'option' || N.first(n) && N.descendants(n, 'name', 'option').length)) {
		N.attr(s, '\u0000none') !== null && N.delattr(s, '\u0000none');
		mirrorlater(s);
	}
}
// those the parser has come to before script next (0: all of them)
let mirrorsleft = null;
function mirrorparsed(next) {
	mirrorsleft ||= N.descendants(1, 'name', 'selectedcontent').map((i) => mirrorof(i)).filter((s, k, l) => s && l.indexOf(s) === k);
	if (!mirrorsleft.length)
		return;
	mirrors = true;
	mirrorsleft = mirrorsleft.filter((s) => {
		if (next && !(wrap(s).compareDocumentPosition(wrap(next)) & 4 && !wrap(s).contains(wrap(next))))
			return true;
		for (const i of N.attr(s, 'multiple') !== null ? N.descendants(s, 'name', 'selectedcontent') : [])
			if (mirrorof(i) === s && N.first(i))
				mirror(i, 0);
		mirrorselect(s);
		return false;
	});
}
