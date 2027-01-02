// animate.js: animations (part of dom.js, put where it has this file's
// name): Web Animations 1, and CSS's animations and transitions as
// objects of it.  Times are kept here; what an animation shows is the
// style engine's to work out (style.b, "timed"): it is told, in
// attributes of the target's own, which keyframes are how far along
// ('\0fx', a record each, in composite order) and a script's keyframes
// ('\0kf').  The engine tells in turn (N.motions) which elements' styles
// name animations, and which values changed that are to go gradually.

const REC = '\x1e', FLD = '\x1f';

// ---- the document's time ----

let tasktime = null, tasksame = -1;
// the same all through a task, as between one frame and the next
function now() {
	const t = N.taskno();
	if (t !== tasksame)
		(tasksame = t, tasktime = N.now());
	return tasktime;
}
// Where a picture is asked for of a given moment (WPT's reftests,
// /env/animtime), the clock stands still once the page has loaded and
// says no more that it is to be waited for, as the picture is then taken
const STILL = N.still();	// ms, or -1: as it goes
let stopped = null;
function clock() {
	if (STILL < 0)
		return now();
	const wait = /\breftest-wait\b/.test(document.documentElement ? document.documentElement.getAttribute('class') || '' : '');
	if (stopped === null || wait) {
		if (document.readyState !== 'complete')
			return now();
		stopped = now() + (stopped === null && !wait ? STILL : 0);	// (never back: set-animation-end-2)
	}
	return stopped;
}

class AnimationTimeline {
	constructor(...key) { if (key[0] !== KEY) throw new TypeError('Illegal constructor'); }
	get duration() { return null; }
	get currentTime() { return null; }
}
class DocumentTimeline extends AnimationTimeline {
	constructor(o) {
		super(KEY);
		hidden(this, {_o: o && +o.originTime || 0});
	}
	get currentTime() { return clock() - this._o; }
}
// Scroll-driven Animations 1: a timeline that is how far a scroller is
// scrolled, or a subject through it.  Layout knows where that is: the
// style engine is told which, as animation-timeline names one
function lineis(t, c = ScrollTimeline) {
	if (!(t instanceof c) || !Object.hasOwn(t, '_ax'))
		throw new TypeError('Illegal invocation');
	return t;
}
class ScrollTimeline extends AnimationTimeline {
	constructor(o = {}) {
		super(KEY);
		o = o || {};
		const src = o.source === undefined ? document.scrollingElement : o.source;
		if (src !== null && !(src instanceof Element))
			throw new TypeError("Failed to construct 'ScrollTimeline': Failed to read the 'source' property from 'ScrollTimelineOptions': Failed to convert value to 'Element'.");
		hidden(this, {_src: src, _ax: o.axis === undefined ? 'block' : enumof(o.axis, ['block', 'inline', 'x', 'y'], 'ScrollAxis')});
	}
	get source() { return lineis(this)._src; }
	get axis() { return lineis(this)._ax; }
	get duration() { return CSS.percent(100); }
	get currentTime() {
		const l = this._src && this._src.isConnected ? lineof(this._src, this._css()) : null;
		return l && l.at !== null ? CSS.percent(l.at * 100) : null;
	}
	_css() {
		if (!this._src)
			return 'none';
		const i = idof(this._src);
		return `scroll(${isviewportel(i) ? rootel() : i} ${this._ax})`;
	}
}
// what the engine has of timeline t (as animation-timeline has it), asked
// of element el, and of range r of it; null for none
let lines = null;	// what lineof has been told while nothing can move (tick)
function lineof(el, t, r = 'normal') {
	const k = lines && idof(el) + ' ' + t + FLD + r;
	if (lines && lines.has(k))
		return lines.get(k);
	const l = lineof1(el, t, r);
	if (lines)
		lines.set(k, l);
	return l;
}
function lineof1(el, t, r) {	// (asked as styles are brought up to now: it asks for none itself, as quirks mode's scrollingElement does)
	const v = N.computed(idof(el), '\0tl ' + t + FLD + r).split(' ');
	if (v.length < 4)
		return null;
	const at = (k) => v.length > 5 ? +v[k] : null, d = G.devicePixelRatio || 1;
	return {kind: v[0], src: +v[1] ? wrap(+v[1]) : N.quirks ? document.body : document.scrollingElement, ax: v[2], subj: +v[3] ? wrap(+v[3]) : null,
		i0: at(4) / d, i1: at(5) / d, at: at(6), r0: at(7), r1: at(8), from: at(9) / d, till: at(10) / d, edge: at(11) === 1};
}
class ViewTimeline extends ScrollTimeline {
	constructor(o) {
		super({source: null, axis: o && o.axis});
		o = o || {};
		const bad = (w) => { throw new TypeError("Failed to construct 'ViewTimeline': " + w); };
		if (o.subject !== undefined && o.subject !== null && !(o.subject instanceof Element))
			bad("Failed to read the 'subject' property from 'ViewTimelineOptions': Failed to convert value to 'Element'.");
		let l = [];
		if (typeof o.inset === 'string') {	// (as view-timeline-inset has it)
			const d = declared('view-timeline-inset', o.inset);
			if (!d || commapieces(d.text).length !== 1 || relativelength(d.text))
				bad('Invalid inset');
			l = [d.text];
		} else if (o.inset !== undefined) {
			if (o.inset === null || typeof o.inset !== 'object')
				bad('Invalid inset');
			l = o.inset instanceof CSSStyleValue ? [o.inset] : [...o.inset];
			if (l.length === 0 || l.length > 2)
				bad('Invalid inset');
			l = l.map((v) => {
				if (typeof v === 'string')
					v = new CSSKeywordValue(v);
				if (v instanceof CSSKeywordValue ? v.value !== 'auto' : !(v instanceof CSSNumericValue) || !declared('view-timeline-inset', String(v)) || relativelength(String(v)))
					bad('Invalid inset');
				return v;
			});
		}
		hidden(this, {_subj: o.subject || null, _inset: l.map(String).join(' ')});
	}
	_line() { return this._subj && this._subj.isConnected ? lineof(this._subj, this._css()) : null; }
	get subject() { return lineis(this, ViewTimeline)._subj; }
	get source() { const l = lineis(this, ViewTimeline)._line(); return l && l.src; }
	get startOffset() { const l = lineis(this, ViewTimeline)._line(); return l && l.at !== null ? CSS.px(l.from) : null; }
	get endOffset() { const l = lineis(this, ViewTimeline)._line(); return l && l.at !== null ? CSS.px(l.till) : null; }
	get currentTime() { const l = this._line(); return l && l.at !== null ? CSS.percent(l.at * 100) : null; }
	_css() { return this._subj ? `view(${idof(this._subj)} ${this._ax} ${this._inset})` : 'none'; }
}
// one a style sheet's animation names: its text.  What scripts are given
// is the timeline it is, the same for all that name it
const SHEETLINES = new Map();
class NamedTimeline extends ScrollTimeline {
	constructor(el, t) { super({source: null}); hidden(this, {_el: el, _t: t}); }
	_real() {
		const l = lineof(this._el, this._t);
		if (!l)
			return null;
		const k = [/^--/.test(this._t) ? '' : idof(this._el), l.kind, idof(l.src), l.ax, l.subj ? idof(l.subj) + ' ' + l.i0 + ' ' + l.i1 : ''].join(' ');
		let t = SHEETLINES.get(k);
		if (!t)
			SHEETLINES.set(k, t = l.kind === 'view' ? new ViewTimeline({subject: l.subj, axis: l.ax, inset: [CSS.px(l.i0), CSS.px(l.i1)]}) : new ScrollTimeline({source: l.src, axis: l.ax}));
		return t;
	}
	get source() { const l = lineof(this._el, this._t); return l && l.src; }
	get currentTime() { const l = lineof(this._el, this._t); return l && l.at !== null ? CSS.percent(l.at * 100) : null; }
	_css() { return this._t; }
}
// one side of an animation's range as a script gives it, in animation-range's
// text; and as a script is given it (Scroll-driven Animations 1 A)
const RANGENAMES = ['cover', 'contain', 'entry', 'exit', 'entry-crossing', 'exit-crossing', 'scroll'];
const RELATIVELEN = /\d(?:r?(?:em|ex|ch|ic|lh|cap)|[sld]?v(?:w|h|i|b|min|max)|cq(?:w|h|i|b|min|max))\b/i;
const relativelength = (t) => RELATIVELEN.test(t);
function rangeend(r, end) {
	const bad = () => { throw new TypeError(`Animation range must be a name <length-percent> pair`); };
	if (r === undefined)
		return 'normal';
	let t;
	if (r !== null && typeof r === 'object' && !(r instanceof CSSNumericValue)) {
		const n = r.rangeName === undefined || r.rangeName === null || r.rangeName === 'none' ? '' : str(r.rangeName), o = r.offset;
		if (n !== '' && !RANGENAMES.includes(n) || o !== undefined && !(o instanceof CSSNumericValue))
			bad();
		t = (n + ' ' + (o === undefined ? n !== '' ? '' : end ? '100%' : '0%' : o)).trim();
	} else
		t = str(r).trim();
	if (lower(t) === 'normal')
		return 'normal';
	const d = t === '' || WIDE.test(t) || hasvars(t) ? null : declared(end ? 'animation-range-end' : 'animation-range-start', t);
	if (!d || relativelength(t) || commapieces(d.text).length !== 1)
		bad();
	return d.text;
}
function rangesaid(t, end) {
	if (t === 'normal')
		return t;
	const m = /^(?:(cover|contain|entry|exit|entry-crossing|exit-crossing|scroll)(?:\s+|$))?(.*)$/i.exec(t.trim());
	let o = m[2] === '' ? CSS.percent(end ? 100 : 0) : CSSNumericValue.parse(m[2]);
	const s = sumvalue(o);
	if (o instanceof CSSUnitValue && o.unit !== 'percent')
		o = o.to('px');
	else if (s && s.length === 1 && o instanceof CSSMathValue && Object.keys(s[0][1]).length === 1)
		try { o = o.to(Object.keys(s[0][1])[0]); } catch (x) { }
	return {rangeName: m[1] ? lower(m[1]) : 'none', offset: o};
}

// ---- timing functions (Easing 1) ----

const EASES = {ease: [0.25, 0.1, 0.25, 1], 'ease-in': [0.42, 0, 1, 1], 'ease-out': [0, 0, 0.58, 1], 'ease-in-out': [0.42, 0, 0.58, 1]};
const EASINGS = new Map();	// text -> [its canonical text, its function]
// A curve's numbers are written with six digits and kept with all they
// were given (0.2333333 of the way from 10px to 100% is a whole pixel and
// 0.233333 is not): by the text a style attribute has for them.
const CURVES = new Map(), CURVE = /cubic-bezier\(([-+.\de\s,]*)\)/gi;
function wholecurves(given, text) {
	const g = [...given.matchAll(CURVE)], w = [...text.matchAll(CURVE)];
	if (g.length !== w.length)
		return;
	if (CURVES.size > 500)
		CURVES.clear();
	g.forEach((m, i) => {
		if (m[1].length > 24) {
			CURVES.set(w[i][0], m[1].split(',').map(Number));
			EASINGS.delete(w[i][0]);
		}
	});
}
function easing(t) {
	t = str(t);
	let r = EASINGS.get(t);
	if (r === undefined) {
		const d = t.trim() === '' || hasvars(t) || WIDE.test(t.trim()) ? null : declared('transition-timing-function', t.trim());
		r = d && commapieces(d.text).length === 1 ? [d.text, null] : null;
		if (r) {	// (the numbers as given, not as written: 0.2333333 is not 0.233333)
			const m = /^\s*cubic-bezier\(([-+.\de\s,]*)\)\s*$/i.exec(t), a = m && m[1].split(',').map(Number);
			if (a && a.length === 4 && !a.some(isNaN))
				r = [a.some((x) => String(x).length > 8) ? `cubic-bezier(${a.join(', ')})` : d.text, bezier(...CURVES.get(d.text) || a)];
			else
				r[1] = easefn(d.text);
		}
		if (EASINGS.size > 500)
			EASINGS.clear();
		EASINGS.set(t, r);
	}
	if (r === null)
		throw new TypeError(`'${t}' is not a valid value for easing`);
	return r;
}
function easefn(t) {
	if (t === 'linear')
		return (p) => p;
	if (EASES[t])
		return bezier(...EASES[t]);
	if (t === 'step-start')
		t = 'steps(1, start)';
	else if (t === 'step-end')
		t = 'steps(1)';
	const m = /^([-a-z]+)\((.*)\)$/.exec(t), a = commapieces(m[2]);
	if (m[1] === 'cubic-bezier')
		return bezier(...a.map((x) => numof(x)));
	if (m[1] === 'steps') {
		const n = numof(a[0]), at = a[1] || 'end';
		const jumps = at === 'jump-none' ? n - 1 : at === 'jump-both' ? n + 1 : n;
		return (p, before) => {
			let s = Math.floor(p * n);
			if (at === 'jump-start' || at === 'start' || at === 'jump-both')
				s++;
			if (before && p * n % 1 === 0)
				s--;
			if (p >= 0 && s < 0)
				s = 0;
			if (p <= 1 && s > jumps)
				s = jumps;
			return s / jumps;
		};
	}
	if (m[1] === 'linear') {
		const pts = a.map((x) => {
			const w = x.split(/\s+(?![^(]*\))/), n = w.filter((y) => !y.endsWith('%')).map(numof), p = w.filter((y) => y.endsWith('%')).map((y) => parseFloat(y) / 100);
			return [n[0], p];
		}).flatMap(([y, p]) => p.length === 2 ? [[p[0], y], [p[1], y]] : [[p.length ? p[0] : null, y]]);
		if (pts[0][0] === null)
			pts[0][0] = 0;
		if (pts[pts.length-1][0] === null)
			pts[pts.length-1][0] = 1;
		let most = -Infinity;
		for (const q of pts)
			if (q[0] !== null)
				most = q[0] = Math.max(q[0], most);
		for (let k = 1; k < pts.length; k++)
			if (pts[k][0] === null) {
				let j = k;
				while (pts[j][0] === null)
					j++;
				const x0 = pts[k-1][0], x1 = pts[j][0];
				for (let i = k; i < j; i++)
					pts[i][0] = x0 + (x1 - x0) * (i - k + 1) / (j - k + 1);
			}
		return (p) => {
			if (pts.length === 1)
				return pts[0][1];
			let k = pts.length - 1;
			while (k > 0 && pts[k][0] > p)
				k--;
			if (k === pts.length - 1)
				k--;
			const [x0, y0] = pts[k], [x1, y1] = pts[k+1];
			return x1 === x0 ? y1 : y0 + (y1 - y0) * (p - x0) / (x1 - x0);
		};
	}
	return (p) => p;
}
function numof(t) {
	const v = parsenumeric(t), s = v && sumvalue(v);
	return s && s.length === 1 ? s[0][0] : parseFloat(t);
}
function bezier(x1, y1, x2, y2) {
	const at = (a, b, t) => ((1 - 3 * b + 3 * a) * t + (3 * b - 6 * a)) * t * t + 3 * a * t;
	return (p) => {
		if (p <= 0) {
			const s = x1 > 0 ? y1 / x1 : y1 !== 0 ? 0 : x2 > 0 ? y2 / x2 : y2 === 0 ? 1 : 0;
			return p * s;
		}
		if (p >= 1) {
			const s = x2 < 1 ? (y2 - 1) / (x2 - 1) : y2 !== 1 ? 0 : x1 < 1 ? (y1 - 1) / (x1 - 1) : y1 === 1 ? 1 : 0;
			return 1 + (p - 1) * s;
		}
		let lo = 0, hi = 1, t = p;
		for (let k = 0; k < 50; k++) {
			const x = at(x1, x2, t);
			if (Math.abs(x - p) < 1e-14)
				break;
			if (x < p)
				lo = t;
			else
				hi = t;
			t = (lo + hi) / 2;
		}
		return at(y1, y2, t);
	};
}

// ---- effects ----

const DIRECTIONS = ['normal', 'reverse', 'alternate', 'alternate-reverse'], FILLS = ['none', 'forwards', 'backwards', 'both', 'auto'];
const COMPOSITES = ['replace', 'add', 'accumulate'];
function enumof(v, l, what) {
	if (!l.includes(v = str(v)))
		throw new TypeError(`The provided value '${v}' is not a valid enum value of type ${what}.`);
	return v;
}
function msof(v, what) {	// a time: ms, or a CSSNumericValue of one, or a percentage of a scroll timeline
	if (v instanceof CSSUnitValue && v.unit === 'percent')
		return v;
	if (v instanceof CSSNumericValue)
		return v.to('ms').value;
	if (!isFinite(v = +v))
		throw new TypeError(what + ' must be finite');
	return v;
}
// what of a timing dictionary is given, checked (Web Animations 1 §6.10.2)
function timingof(o) {
	const r = {};
	if (o === undefined || o === null)
		return r;
	if (typeof o !== 'object')
		o = {duration: o};
	const get = (k, f) => { const v = o[k]; if (v !== undefined) r[k] = f(v); };
	get('delay', (v) => msof(v, 'delay'));
	get('direction', (v) => enumof(v, DIRECTIONS, 'PlaybackDirection'));
	get('duration', (v) => {
		if (typeof v === 'number' || typeof v === 'object' && v !== null) {
			v = v instanceof CSSNumericValue ? v.to('ms').value : +v;
			if (v !== v || v < 0)
				throw new TypeError('duration must be non-negative or auto');
			return v;
		}
		if (str(v) !== 'auto')
			throw new TypeError(`duration must be non-negative or auto`);
		return 'auto';
	});
	get('easing', (v) => easing(v)[0]);
	get('endDelay', (v) => msof(v, 'endDelay'));
	get('fill', (v) => enumof(v, FILLS, 'FillMode'));
	get('iterationStart', (v) => {
		if (!isFinite(v = +v) || v < 0)
			throw new TypeError('iterationStart must be non-negative');
		return v;
	});
	get('iterations', (v) => {
		if ((v = +v) !== v || v < 0)
			throw new TypeError('iterationCount must be non-negative');
		return v;
	});
	return r;
}
class AnimationEffect {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_anim: null, _t: {delay: 0, direction: 'normal', duration: 'auto', easing: 'linear', endDelay: 0, fill: 'auto', iterationStart: 0, iterations: 1}});
	}
	getTiming() { return Object.assign({}, this._t); }
	// its times; on a scroll timeline as parts of the whole of it, in
	// percent (Web Animations 2 §4.9, normalize specified timing)
	_times() {
		const t = this._t;
		if (!this._anim || !this._anim._scrolled())
			return {delay: +t.delay || 0, duration: t.duration === 'auto' ? 0 : t.duration, endDelay: +t.endDelay || 0};
		const [a, b] = this._anim._range(), all = Math.max(b - a, 0);
		if (this._parted()) {	// delays that are parts of it
			const d0 = (t.delay.value || 0) / 100 * all, d1 = (t.endDelay.value || 0) / 100 * all;
			return {delay: d0, duration: t.iterations === 0 || t.iterations === Infinity ? 0 : Math.max(all - d0 - d1, 0) / t.iterations, endDelay: d1};
		}
		if (t.duration === 'auto')
			return {delay: 0, duration: t.iterations === 0 || t.iterations === Infinity ? 0 : all / t.iterations, endDelay: 0};
		const whole = t.delay + (t.duration === 0 || t.iterations === 0 ? 0 : t.duration * t.iterations) + t.endDelay;
		if (whole === Infinity && t.iterations !== Infinity)	// (no part of that is a delay)
			return {delay: 0, duration: all / t.iterations, endDelay: 0};
		if (whole === 0 || whole === Infinity)
			return {delay: 0, duration: 0, endDelay: 0};
		const f = all / whole;
		return {delay: t.delay * f, duration: t.duration * f, endDelay: t.endDelay * f};
	}
	_parted() { return typeof this._t.delay === 'object' || typeof this._t.endDelay === 'object'; }
	_dur() { return this._times().duration; }
	_active() { const t = this._t, d = this._times().duration; return d === 0 || t.iterations === 0 ? 0 : d * t.iterations; }
	_end() { const t = this._times(); return Math.max(0, t.delay + this._active() + t.endDelay); }
	// where it is at local time l (null: unresolved): [phase, progress, iteration]
	_at(l) {
		const t = Object.assign({}, this._t, this._times()), dur = t.duration, act = this._active(), end = this._end();
		const back = this._anim ? this._anim._rate < 0 : false;
		if (l === null)
			return ['idle', null, null];
		const b0 = Math.max(Math.min(t.delay, end), 0), a0 = Math.max(Math.min(t.delay + act, end), 0);
		const edge = this._anim && (this._anim._force || this._anim._scrolled() && this._anim._atedge());	// (committed: its ends are in it, Web Animations 1 6.4.18)
		const held = this._anim && this._anim._held && this._anim._hold === 0;	// (its trigger is awaited: it is yet to begin)
		const phase = held || l < b0 || back && l === b0 && !edge ? 'before' : l > a0 || !back && l === a0 && !edge ? 'after' : 'active';
		const fill = t.fill === 'auto' ? 'none' : t.fill;
		let at;
		if (phase === 'before')
			at = fill === 'backwards' || fill === 'both' ? Math.max(l - t.delay, 0) : null;
		else if (phase === 'after')
			at = fill === 'forwards' || fill === 'both' ? Math.max(Math.min(l - t.delay, act), 0) : null;
		else
			at = l - t.delay;
		if (at === null)
			return [phase, null, null];
		let overall = dur === 0 ? (phase === 'before' ? 0 : t.iterations) : at / dur;
		overall += t.iterationStart;
		let p = overall === Infinity ? t.iterationStart % 1 : overall % 1;
		if (p === 0 && (phase === 'active' || phase === 'after') && at === act && t.iterations !== 0)
			p = 1;
		const k = phase === 'after' && t.iterations === Infinity ? Infinity : p === 1 ? Math.floor(overall) - 1 : Math.floor(overall);
		let fwd = t.direction === 'normal';
		if (t.direction === 'alternate' || t.direction === 'alternate-reverse') {
			const d = t.direction === 'alternate' ? k : k + 1;
			fwd = d === Infinity || d % 2 === 0;
		}
		const directed = fwd ? p : 1 - p;
		const left = phase === 'before' && fwd || phase === 'after' && !fwd;	// (a step is taken from its left)
		return [phase, easing(t.easing)[1](directed, left), k, left];
	}
	getComputedTiming() {
		const r = this.getTiming(), l = this._anim ? this._anim._time() : null, [, p, k] = this._at(l);
		if (r.fill === 'auto')
			r.fill = 'none';
		if (r.duration === 'auto')
			r.duration = 0;
		const n = this._times(), out = (v) => this._anim ? this._anim._out(v) : v;
		if (this._anim && this._anim._scrolled())
			r.duration = out(n.duration);
		return Object.assign(r, {activeDuration: out(this._active()), currentIteration: k, endTime: out(this._end()), localTime: out(l), progress: p});
	}
	updateTiming(o = undefined) {
		const t = timingof(o);
		if (t.iterations === Infinity && this._anim && this._anim._scrolled())
			throw new TypeError("Failed to execute 'updateTiming' on 'AnimationEffect': Effect iterations must be finite when associated with a scroll timeline");
		Object.assign(this._t, t);
		if (this._anim) {
			this._anim._own(o);
			this._anim._finish(false, false);
			this._anim._sync();
		}
	}
}

const cssname = (p) => p === 'cssFloat' ? 'float' : p === 'cssOffset' ? 'offset' : p.startsWith('--') ? p : kebab(p);
const idlname = (p) => p === 'float' ? 'cssFloat' : p === 'offset' ? 'cssOffset' : p.startsWith('--') ? p : camel(p);
function animatable(p) {	// a property a keyframe may name (as an IDL attribute: no dash of its own)
	if (p === 'float' || p === 'offset' || !p.startsWith('--') && p.includes('-'))
		return null;
	const c = cssname(p), d = cssprop(c);
	return d === null || /^(?:animation|transition)|^(?:contain|direction|text-combine-upright|text-orientation|unicode-bidi|will-change|writing-mode)$/.test(d.name) ? null : c;
}
// keyframes as a script gives them (Web Animations 1 §6.4.3)
function keyframesof(kf) {
	if (kf === null || kf === undefined)
		return [];
	if (typeof kf !== 'object' && typeof kf !== 'function')
		throw new TypeError("Keyframes must be null or an object");
	const fr = [];
	const it = kf[Symbol.iterator];
	const props = (o) => Object.keys(o).map((k) => [k, animatable(k)]).filter(([, c]) => c !== null).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0);
	if (it !== undefined && it !== null) {
		if (typeof it !== 'function')
			throw new TypeError('Object must have a callable @@iterator property.');
		for (const k of {[Symbol.iterator]: () => it.call(kf)}) {
			if (k !== null && k !== undefined && typeof k !== 'object' && typeof k !== 'function')
				throw new TypeError('Keyframes must be objects, or null or undefined');
			const o = k === null || k === undefined ? {} : k;
			const f = {offset: null, easing: 'linear', composite: 'auto', props: new Map()};
			let v;
			if ((v = o.composite) !== undefined) f.composite = enumof(v, [...COMPOSITES, 'auto'], 'CompositeOperationOrAuto');
			if ((v = o.easing) !== undefined) f.easing = str(v);
			if ((v = o.offset) !== undefined && v !== null) f.offset = offsetof(v);
			for (const [n, c] of props(o))
				f.props.set(c, str(o[n]));
			fr.push(f);
		}
	} else {
		const list = (v) => v !== null && typeof v === 'object' && typeof v[Symbol.iterator] === 'function' ? [...v] : [v];
		const c0 = kf.composite, e0 = kf.easing, o0 = kf.offset;
		const comp = c0 === undefined ? [] : list(c0).map((v) => enumof(v, [...COMPOSITES, 'auto'], 'CompositeOperationOrAuto'));
		const ease = e0 === undefined ? [] : list(e0).map(str);
		const offs = o0 === undefined ? [] : list(o0).map((v) => v === null || v === undefined ? null : offsetof(v));
		const by = new Map();
		for (const [n, c] of props(kf)) {
			const l = list(kf[n]).map(str);
			l.forEach((v, k) => {
				const o = l.length === 1 ? 1 : k / (l.length - 1);
				if (!by.has(o))
					by.set(o, {offset: null, computed: o, easing: 'linear', composite: 'auto', props: new Map()});
				by.get(o).props.set(c, v);
			});
		}
		fr.push(...[...by.values()].sort((a, b) => a.computed - b.computed));
		offs.forEach((o, k) => { if (fr[k]) fr[k].offset = o; });
		const el = ease.length ? ease : ['linear'];
		fr.forEach((f, k) => { f.easing = el[k % el.length]; if (comp.length) f.composite = comp[k % comp.length]; });
		for (const e of ease)	// (each is to be one, used or not)
			easing(e);
	}
	let last = 0;
	for (const f of fr) {
		if (f.offset === null || f.offset instanceof RangeOffset)
			continue;
		if (f.offset < last)
			throw new TypeError('Offsets must be monotonically non-decreasing.');
		last = f.offset;
	}
	for (const f of fr) {
		f.easing = easing(f.easing)[0];
		if (f.offset !== null && !(f.offset instanceof RangeOffset) && (f.offset < 0 || f.offset > 1))
			throw new TypeError('Offsets must be null or in the range [0,1].');
		for (const [c, v] of f.props)	// (one that is no value of its property is not there)
			if (!c.startsWith('--') && !hasvars(v)) {
				const d = declared(c, v.trim());
				if (!d)
					f.props.delete(c);
				else
					f.props.set(c, d.text);
			}
	}
	spread(fr);
	return fr;
}
// a keyframe's place along a range of a timeline (entry 25%): where that
// is of the whole its animation says (Scroll-driven Animations 1 (4.4))
class RangeOffset {
	constructor(name, pct) { (this.name = name, this.pct = pct); }
	toString() { return `${this.name} ${this.pct}%`; }
}
const RANGEOFFSET = /^\s*(?:(cover|contain|entry|exit|entry-crossing|exit-crossing|scroll)\s+)?([-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?)%\s*$/i;
function offsetof(v) {
	if (v instanceof CSSUnitValue && v.unit === 'percent')
		return v.value / 100;
	if (v !== null && typeof v === 'object' && v.rangeName !== undefined) {
		const o = v.offset === undefined ? CSS.percent(0) : typeof v.offset === 'string' ? CSSNumericValue.parse(v.offset) : v.offset;
		if (!(o instanceof CSSUnitValue) || o.unit !== 'percent')
			throw new TypeError('CSSNumericValue must be a percentage for a keyframe offset.');
		if (v.rangeName !== 'none')
			enumof(v.rangeName, RANGENAMES, 'TimelineRange');
		return v.rangeName === 'none' ? o.value / 100 : new RangeOffset(str(v.rangeName), o.value);
	}
	if (typeof v === 'string') {
		const m = RANGEOFFSET.exec(v), c = m ? null : /^\s*(?:(cover|contain|entry|exit|entry-crossing|exit-crossing|scroll)\s+)?(calc\(.*\))\s*$/i.exec(v);
		if (m)
			return m[1] ? new RangeOffset(lower(m[1]), +m[2]) : +m[2] / 100;
		if (c) {	// (a percentage, or alone a number)
			const s = sumvalue(CSSNumericValue.parse(c[2]));
			if (s && s.length === 1) {
				const u = Object.keys(s[0][1]);
				if (u.length === 1 && u[0] === 'percent')
					return c[1] ? new RangeOffset(lower(c[1]), s[0][0]) : s[0][0] / 100;
				if (u.length === 0 && !c[1])
					return s[0][0];
			}
		}
	}
	if (!isFinite(v = +v))
		throw new TypeError('The provided double value is non-finite.');
	return v;
}
// missing offsets spaced evenly between known ones (Web Animations 1 §5.3.4)
function spread(fr) {
	for (const f of fr)
		f.computed = f.offset instanceof RangeOffset ? null : f.offset;
	fr = fr.filter((f) => !(f.offset instanceof RangeOffset));
	const n = fr.length;
	if (n === 0)
		return;
	if (fr[n-1].computed === null)
		fr[n-1].computed = 1;
	if (fr[0].computed === null)
		fr[0].computed = 0;
	for (let i = 1; i < n; i++)
		if (fr[i].computed === null) {
			let j = i;
			while (fr[j].computed === null)
				j++;
			const a = fr[i-1].computed, b = fr[j].computed;
			for (let k = i; k < j; k++)
				fr[k].computed = a + (b - a) * (k - i + 1) / (j - i + 1);
		}
}
const KFPSEUDO = /^::?(?:before|after|first-line|first-letter)$|^::(?:marker|placeholder|backdrop|file-selector-button|checkmark|picker-icon|selection|scroll-marker|scroll-button|details-content|view-transition)/;
let effectseq = 0;
class KeyframeEffect extends AnimationEffect {
	constructor(target, kf, opts) {
		super(KEY);
		hidden(this, {_n: effectseq++, _target: null, _pe: null, _frames: [], _comp: 'replace', _iter: 'replace', _css: null});
		if (arguments.length === 1 && target instanceof KeyframeEffect) {
			const s = target;
			(this._target = s._target, this._pe = s._pe, this._comp = s._comp, this._iter = s._iter);
			Object.assign(this._t, s._t);
			this._frames = s._framed().map((f) => Object.assign({}, f, {props: new Map(f.props)}));
			return;
		}
		if (arguments.length === 0)
			throw new TypeError("Failed to construct 'KeyframeEffect': 1 argument required, but only 0 present.");
		if (target !== null && target !== undefined && !(target instanceof Element))
			throw new TypeError("Failed to construct 'KeyframeEffect': parameter 1 is not of type 'Element'.");
		this._target = target || null;
		if (opts !== undefined && opts !== null && typeof opts === 'object') {
			let v;
			if ((v = opts.composite) !== undefined) this._comp = enumof(v, COMPOSITES, 'CompositeOperation');
			if ((v = opts.iterationComposite) !== undefined) this._iter = enumof(v, ['replace', 'accumulate'], 'IterationCompositeOperation');
			if ((v = opts.pseudoElement) !== undefined) this._pe = pseudoof(v);
		}
		Object.assign(this._t, timingof(opts));
		this._frames = keyframesof(kf);
	}
	get target() { return this._target; }
	set target(e) {
		if (e !== null && e !== undefined && !(e instanceof Element))
			throw new TypeError("Failed to set the 'target' property on 'KeyframeEffect': Failed to convert value to 'Element'.");
		this._retarget(() => { this._target = e || null; });
	}
	get pseudoElement() { return this._pe; }
	set pseudoElement(v) { v = pseudoof(v); this._retarget(() => { this._pe = v; }); }
	_retarget(f) {
		const a = this._anim;
		if (a) a._leave();
		f();
		if (a) a._sync();
	}
	get composite() { return this._comp; }
	set composite(v) { if (COMPOSITES.includes(v = str(v))) { this._comp = v; if (this._anim) this._anim._sync(); } }
	get iterationComposite() { return this._iter; }
	set iterationComposite(v) { if (['replace', 'accumulate'].includes(v = str(v))) this._iter = v; }
	// its keyframes: a style sheet's are read there each time
	_framed() { return this._css ? this._css() : this._frames; }
	getKeyframes() {
		let l = this._framed();
		const sheets = this._css && !this._trans, el = this._target;
		if (sheets && (!el || !el.isConnected || N.computed(1, '\0unshown ' + idof(el)) !== ''))
			l = saidframes(l);
		return l.map((f) => {
			const ro = f.offset instanceof RangeOffset;
			const o = {offset: ro ? {rangeName: f.offset.name, offset: CSS.percent(f.offset.pct)} : f.offset, computedOffset: ro ? this._anim ? this._anim._place(f.offset) : null : f.computed, easing: f.easing, composite: f.composite};
			for (const [c, v] of f.props)
				if (!sheets || !c.startsWith('--'))
					o[idlname(c)] = v;
			return o;
		});
	}
	setKeyframes(kf) {
		this._frames = keyframesof(kf);
		this._css = null;
		if (this._anim)
			(this._anim._ownframes = true, this._anim._sync());
	}
}
function pseudoof(v) {
	if (v === null || v === undefined)
		return null;
	v = str(v);
	if (!KFPSEUDO.test(v))
		throw domerr('SyntaxError', `'${v}' is not a valid pseudo-element.`);
	return v.replace(/^:(?=[a-z])/, '::');
}

// ---- animations ----

const PENDING = new Set(), LIVE = new Set();	// waiting for a frame to begin or stop at; and those told of each frame
const BYTARGET = new Map();	// "node::pseudo" -> its animations
let animseq = 0;
const AnimationPlaybackEvent = evclass('AnimationPlaybackEvent', Event, {currentTime: null, timelineTime: null});

// a promise, made when it is first asked for: few are, and what it is
// kept with is looked at for a then as it is
function promise() {
	let p = null, st = 0, v, ok, no;
	return {done: false,
		get p() {
			if (p === null) {
				p = new Promise((a, b) => { ok = a; no = b; });
				if (st === 1)
					ok(v);
				else if (st === 2)
					(p.catch(() => {}), no(v));
			}
			return p;
		},
		ok(x) { p !== null ? ok(x) : st || (st = 1, v = x); },
		no(x) { p !== null ? (p.catch(() => {}), no(x)) : st || (st = 2, v = x); }};
}
class Animation extends EventTarget {
	constructor(effect, timeline) {
		super();
		if (effect !== undefined && effect !== null && !(effect instanceof AnimationEffect))
			throw new TypeError("Failed to construct 'Animation': parameter 1 is not of type 'AnimationEffect'.");
		hidden(this, {_id: '', _effect: null, _line: timeline !== undefined ? timeline : document.timeline, _start: null, _hold: null, _prev: null, _rate: 1, _next: null,
			_task: null, _ready: promise(), _over: promise(), _n: animseq++, _r0: 'normal', _r1: 'normal', _r0set: false, _r1set: false, _replaced: 'active', _key: null, _told: 0, _auto: false, _lineset: false, _held: false, _trigger: null});
		this._ready.ok(this);
		this._ready.done = true;
		this.effect = effect || null;
	}
	get id() { return this._id; }
	set id(v) { this._id = str(v); }
	get effect() { flushfor(this); return this._effect; }
	set effect(e) {
		if (e !== null && e !== undefined && !(e instanceof AnimationEffect))
			throw new TypeError("Failed to set the 'effect' property on 'Animation': Failed to convert value to 'AnimationEffect'.");
		e = e || null;
		if (e === this._effect)
			return;
		this._leave();
		// (one taken from its animation has the keyframes its rule has, and no more)
		if (this._effect && this._effect._css && !this._effect._trans)
			(this._effect._frames = saidframes(this._effect._css()), this._effect._css = null);
		if (this._effect)
			this._effect._anim = null;
		if (e && e._anim)
			e._anim.effect = null;
		if (e && e._css)
			(e._frames = saidframes(e._css()), e._css = null);
		if (this._over1 && this._owner)
			(this._ownframes = true, this._ownfx = true);	// what the style says of it is no more for it
		this._effect = e;
		if (e)
			e._anim = this;
		this._finish(false, false);
		this._sync();
	}
	get timeline() { return this._line instanceof NamedTimeline ? this._line._real() : this._line; }
	set timeline(t) {
		flushfor(this);
		this._lineset = true;
		if (t === this.timeline)
			return;
		const was = this._time();
		this._setline(t || null);
		if (this._time() === null && was !== null)
			this._events('cancel', was);
		this._sync();
	}
	_setline(t) {	// (Web Animations 2 §4.4.1)
		const ct = this._time(), was = this._scrolled(), st = this._state(), end = this._end();
		const p = ct === null ? null : end === 0 ? 0 : ct / end;
		this._line = t;
		if (this._scrolled()) {
			this._rates();
			(this._auto = true, this._start = null, this._hold = null);
			if (st === 'running' || st === 'finished')
				this._wait('play');
			else if (st === 'paused' && p !== null)
				this._hold = p * this._end();
		} else if (was && p !== null) {
			(this._auto = false, this._start = null, this._hold = p * this._end());
			if (st === 'running' || st === 'finished')
				this._wait('play');
		}
		if (this._start !== null)
			this._hold = null;
		this._finish(false, false);
	}
	// where its range begins and ends on its scroll timeline, in percent
	_range() {
		if (this._r0 === 'normal' && this._r1 === 'normal')
			return [0, 100];
		const l = this._line, el = l instanceof NamedTimeline ? l._el : l instanceof ViewTimeline ? l._subj : l._src;
		const r = el && lineof(el, l._css(), this._r0 + ' ' + this._r1);
		return r && r.at !== null ? [r.r0 * 100, r.r1 * 100] : [0, 100];
	}
	// where place o of a range is in the range it runs over, null for nowhere
	_place(o) {
		const l = this._line;
		if (!this._scrolled())
			return null;
		const el = l instanceof NamedTimeline ? l._el : l instanceof ViewTimeline ? l._subj : l._src;
		const r = el && lineof(el, l._css(), o + ' ' + o), [a, b] = this._range();
		return r && r.at !== null && b > a ? (r.r0 * 100 - a) / (b - a) : null;
	}
	// whether where it is is for the scripts to say, not the layout: its
	// time was set, or it has what the layout knows nothing of
	_byhand() { return this._scrolled() && this._now() !== null && (!this._auto || this._effect !== null && (this._effect._t.endDelay !== 0 || this._effect._parted() || this._effect._t.duration === Infinity)) && !(this._start === null && this._hold === null); }
	_align() {	// begins where its range does
		if (this._auto && this._hold === null && this._now() !== null)
			this._start = this._range()[this._effectrate() < 0 ? 1 : 0];
	}
	get rangeStart() { flushfor(this); return rangesaid(this._r0, false); }
	set rangeStart(r) { (this._r0 = rangeend(r, false), this._r0set = true); this._ranged(); }
	get rangeEnd() { flushfor(this); return rangesaid(this._r1, true); }
	set rangeEnd(r) { (this._r1 = rangeend(r, true), this._r1set = true); this._ranged(); }
	_ranged() {
		if (this._task === null)
			this._align();
		this._finish(false, false);
		this._sync();
	}
	_scrolled() { return this._line instanceof ScrollTimeline; }
	_now() { const t = this._line ? this._line.currentTime : null; return typeof t === 'number' ? t : t && t.unit === 'percent' ? t.value : null; }
	// its current time, a number (a scroll timeline's: percent)
	_time() {
		if (this._hold !== null)
			return this._hold;
		const t = this._now();
		if (t === null || this._start === null)
			return null;
		const c = (t - this._start) * this._rate + 0;	// (never -0)
		if (this._auto && this._scrolled())	// (finished past its end, as _finish holds others, and not once scrolled back)
			return this._rate > 0 ? Math.min(c, this._end()) : this._rate < 0 ? Math.max(c, 0) : c;
		return c;
	}
	// whether its scroll timeline is as far as it goes, where the interval
	// an effect is active in is closed (Web Animations 2 4.10.2)
	_atedge() {
		const t = this._start === null ? this._hold === null || this._rate === 0 ? null : this._hold / this._rate : this._hold === null || this._auto ? this._now() : this._hold / this._rate + this._start;
		if (t === null)
			return false;
		const l = this._line, r = l instanceof ViewTimeline ? l._line() : l instanceof NamedTimeline ? lineof(l._el, l._t) : null;
		if (r && r.kind === 'view')	// (its ends are not those of what is scrolled)
			return r.edge && Math.abs(t - r.at * 100) < 1e-9;
		return Math.abs(t) < 1e-9 || Math.abs(t - 100) < 1e-9;
	}
	_effectrate() { return this._next !== null ? this._next : this._rate; }
	_end() { return this._effect ? this._effect._end() : 0; }
	_out(v) { return v !== null && this._scrolled() ? CSS.percent(v) : v; }
	_in(v, what) {
		if (v === null || v === undefined)
			return null;
		if (v instanceof CSSNumericValue) {
			if (isbase(v._type, 'time'))
				v = v.to('ms').value;
			else if (!this._scrolled() && isbase(v._type, ''))
				v = v.to('number').value;
			else if (this._scrolled() && isbase(v._type, 'percent'))
				return v.to('percent').value;
			else
				throw new TypeError(`Failed to set the '${what}' property on 'Animation': Invalid ${what} for this timeline.`);
		} else if (!isFinite(v = +v))
			throw new TypeError(`Failed to set the '${what}' property on 'Animation': The provided double value is non-finite.`);
		if (this._scrolled())
			throw new TypeError(`Failed to set the '${what}' property on 'Animation': Invalid ${what}. CSSNumericValue must be a percentage for progress based animations.`);
		return v;
	}
	get startTime() { flushfor(this); return this._out(this._start); }
	set startTime(v) {
		flushfor(this);
		this._auto = false;
		v = this._in(v, 'startTime');
		const t = this._now();
		if (t === null && v !== null)
			this._hold = null;
		const was = this._time(), stood = this._state() === 'paused';
		this._rates();
		this._start = v;
		if (v !== null) {
			if (this._rate !== 0)
				this._hold = null;
		} else
			this._hold = was;
		if (this._task !== null)
			this._settled();
		if (stood !== (this._state() === 'paused'))
			this._said();
		this._finish(true, false);
		this._sync();
	}
	get currentTime() { flushfor(this); return this._out(this._time()); }
	set currentTime(v) {
		flushfor(this);
		if (v === null || v === undefined) {
			if (this._time() !== null)
				throw new TypeError("currentTime may not be changed from resolved to unresolved");
			return;
		}
		v = this._in(v, 'currentTime');
		this._auto = false;
		this._seekto(v);
	}
	_seekto(v) {
		if (this._hold !== null || this._start === null || this._now() === null || this._rate === 0)
			this._hold = v;
		else
			this._start = this._now() - v / this._rate;
		if (this._now() === null)
			this._start = null;
		this._prev = null;
		if (this._task === 'pause') {
			this._hold = v;
			this._rates();
			this._start = null;
			this._settled();
		}
		this._finish(true, false);
		this._sync();
	}
	get playbackRate() { return this._rate; }
	set playbackRate(r) {
		if (!isFinite(r = +r))
			throw new TypeError("Failed to set the 'playbackRate' property on 'Animation': The provided double value is non-finite.");
		flushfor(this);
		this._next = null;
		const was = this._time(), old = this._rate;
		this._rate = r;
		if (this._scrolled()) {	// (4.4.15: turned round about its middle)
			const e = this._end();
			if (this._start !== null && e !== Infinity && old < 0 !== r < 0)
				this._start = e - this._start;
			this._finish(false, false);
		} else if (was !== null)
			this._seekto(was);
		this._sync();
	}
	updatePlaybackRate(r) {
		if (!isFinite(r = +r))
			throw new TypeError("Failed to execute 'updatePlaybackRate' on 'Animation': The provided double value is non-finite.");
		flushfor(this);
		const st = this._state(), ct = this._time();
		this._next = r;
		if (this._task !== null)
			return;
		if (st === 'idle' || st === 'paused' || ct === null)
			this._rates();
		else if (st === 'finished') {
			const t = this._now();
			this._start = r === 0 ? t : t === null ? null : t - ct / r;
			this._rates();
			this._finish(false, false);
		} else
			this._play(false);
		this._sync();
	}
	_rates() { if (this._next !== null) (this._rate = this._next, this._next = null); }
	_state() {
		const ct = this._time();
		if (ct === null && this._start === null && this._task === null)
			return 'idle';
		if (this._task === 'pause' || this._start === null && this._task !== 'play')
			return 'paused';
		const r = this._effectrate();
		return ct !== null && (r > 0 && ct >= this._end() || r < 0 && ct <= 0) ? 'finished' : 'running';
	}
	get playState() { flushfor(this); return this._state(); }
	get replaceState() { return this._replaced; }
	get pending() { flushfor(this); return this._task !== null; }
	get ready() { flushfor(this); return this._ready.p; }
	get finished() { return this._over.p; }
	get overallProgress() { const t = this._time(), e = this._end(); return t === null || !this._effect ? null : e === 0 ? t < 0 ? 0 : 1 : e === Infinity ? 0 : Math.min(Math.max(t / e, 0), 1); }
	_wait(task) {
		this._task = task;
		if (this._ready.done)
			this._ready = promise();
		PENDING.add(this);
		atframe();
	}
	_settled() {	// no longer pending
		this._task = null;
		PENDING.delete(this);
		if (!this._ready.done) {
			const p = this._ready;
			p.done = true;
			if (READIED)
				READIED.push(() => p.ok(this));
			else
				p.ok(this);
		}
	}
	play() { flushfor(this); this._play(true); this._said(); this._sync(); }
	_play(rewind) {
		const aborted = this._task === 'pause', r = this._effectrate(), ct = this._time(), end = this._end();
		let seek = null;
		if (this._scrolled()) {
			if (rewind || this._auto || this._start === null && this._hold === null)
				(this._auto = true, this._start = null, this._hold = null);
			this._wait('play');
			this._finish(false, false);
			return;
		}
		if (rewind && r >= 0 && (ct === null || ct < 0 || ct >= end))
			seek = 0;
		else if (rewind && r < 0 && (ct === null || ct <= 0 || ct > end)) {
			if (end === Infinity)
				throw domerr('InvalidStateError', "Failed to execute 'play' on 'Animation': Cannot play reversed Animation with infinite target effect end.");
			seek = end;
		} else if (r === 0 && ct === null)
			seek = 0;
		if (seek !== null) {
			this._hold = seek;
			this._start = null;
		} else if (this._hold !== null)
			this._start = null;
		if (this._hold === null && seek === null && !aborted && this._next === null)
			return;
		if (this._task !== null)
			this._task = null;
		this._wait('play');
		this._finish(false, false);
	}
	pause() {
		flushfor(this);
		this._said();
		if (this._task === 'pause' || this._state() === 'paused')
			return;
		const r = this._rate, ct = this._time(), end = this._end();
		let seek = null;
		if (ct === null && !this._scrolled()) {
			if (r >= 0)
				seek = 0;
			else if (end === Infinity)
				throw domerr('InvalidStateError', "Failed to execute 'pause' on 'Animation': Cannot play reversed Animation with infinite target effect end.");
			else
				seek = end;
		} else if (ct === null)
			this._auto = true;
		if (seek !== null)
			this._hold = seek;
		if (this._task === 'play')
			this._task = null;
		this._wait('pause');
		this._finish(false, false);
		this._sync();
	}
	// what it was waiting for, at time t of its timeline
	_begin(t) {
		if (t === null)
			return;
		if (this._task === 'play') {
			if (this._auto)
				this._rates();
			this._align();
			if (this._hold !== null) {
				this._rates();
				const s = this._rate === 0 ? t : t - this._hold / this._rate;
				if (this._rate !== 0)
					this._hold = null;
				this._start = s;
			} else if (this._start !== null && this._next !== null) {
				const ct = (t - this._start) * this._rate;
				this._rates();
				if (this._rate === 0)
					(this._hold = ct, this._start = t);
				else
					this._start = t - ct / this._rate;
			}
			this._settled();
			this._finish(false, false);
		} else if (this._task === 'pause') {
			if (this._start === null)
				this._align();
			if (this._start !== null && this._hold === null)
				this._hold = (t - this._start) * this._rate;
			this._rates();
			this._start = null;
			this._settled();
			this._finish(false, false);
		}
	}
	finish() {
		flushfor(this);
		this._said();
		const r = this._effectrate(), end = this._end();
		if (r === 0 || r > 0 && end === Infinity)
			throw domerr('InvalidStateError', "Failed to execute 'finish' on 'Animation': Cannot finish Animation " + (r === 0 ? 'with a playbackRate of 0.' : 'with an infinite target effect end.'));
		this._rates();
		const lim = r > 0 ? end : 0;
		(this._auto = false, this._seekto(lim));
		const t = this._now();
		if (this._start === null && t !== null)
			this._start = t - lim / this._rate;
		if (this._task === 'pause' && this._start !== null)
			(this._hold = null, this._settled());
		else if (this._task === 'play' && this._start !== null)
			this._settled();
		this._finish(true, true);
		this._sync();
	}
	cancel() {
		disarm(this);
		if (this._state() !== 'idle') {
			if (this._task !== null) {
				this._task = null;
				PENDING.delete(this);
				this._rates();
			}
			if (!this._ready.done)
				this._ready.no(domerr('AbortError', 'The user aborted a request.'));
			this._ready = promise();
			this._ready.done = true;
			this._ready.ok(this);
			if (!this._over.done)
				this._over.no(domerr('AbortError', 'The user aborted a request.'));
			this._over = promise();
			const line = this._line ? this._line.currentTime : null;
			EVENTS.push([this._line instanceof DocumentTimeline ? line : null, this, new AnimationPlaybackEvent('cancel', {currentTime: null, timelineTime: line}), 0]);
			atframe();
		}
		const was = this._time();
		(this._hold = null, this._start = null, this._prev = null);
		this._cancelled(was);
		this._sync();
	}
	_cancelled() {}
	reverse() {
		flushfor(this);
		if (this._line === null || this._now() === null)
			throw domerr('InvalidStateError', "Failed to execute 'reverse' on 'Animation': Cannot reverse an animation with no active timeline");
		const was = this._next, stood = this._state() === 'paused';
		this._next = -this._effectrate() || 0;	// (not -0)
		try {
			this._play(true);
		} catch (x) {
			this._next = was;
			throw x;
		}
		if (stood)
			this._said();
		this._sync();
	}
	persist() { this._replaced = 'persisted'; this._sync(); }
	commitStyles() {
		const e = this._effect, el = e && e._target;
		if (el && e._pe !== null || el && !(el.style instanceof CSSStyleDeclaration))
			throw domerr('NoModificationAllowedError', 'Animation target is a pseudo-element.');
		if (!el)
			return;
		if (!el.isConnected || N.computed(idof(el), '\0unshown ' + idof(el)) !== '')
			throw domerr('InvalidStateError', 'Target element is not rendered.');
		motion();	// (the style as it is without this: a transition begins from there)
		const was = this._replaced;
		this._force = true;
		fxsync(this._key || keyof(e), this);
		const s = getComputedStyle(el), r = [];
		const names = new Set();
		for (const f of e._framed())
			for (const c of f.props.keys())
				for (const l of longsof(c))
					names.add(physical(l, idof(el)));
		for (const n of names)
			r.push([n, n === 'line-height' ? String(el.computedStyleMap().get(n)) : n === 'transform' && N.computed(idof(el), '\0transform') || s.getPropertyValue(n)]);
		this._force = false;
		this._replaced = was;
		for (const [n, v] of r)
			el.style.setProperty(n, v);
		fxsync(this._key || keyof(e));
	}
	// whether it has finished, and those who wait for that (Web Animations 1 §4.5.17)
	_finish(seeked, sync) {
		const t0 = this._now(), end = this._end();
		const free = this._start === null || t0 === null ? null : (t0 - this._start) * this._rate;
		const ct = seeked ? this._time() : free;
		if (ct !== null && this._start !== null && this._task === null && !(this._auto && this._scrolled())) {
			if (this._rate > 0 && ct >= end)
				this._hold = seeked ? this._time() : this._prev === null ? end : Math.max(this._prev, end);
			else if (this._rate < 0 && ct <= 0)
				this._hold = seeked ? this._time() : this._prev === null ? 0 : Math.min(this._prev, 0);
			else if (this._rate !== 0 && t0 !== null) {
				if (seeked && this._hold !== null)
					this._start = t0 - this._hold / this._rate;
				this._hold = null;
			}
		}
		this._prev = this._time();
		if (this._state() === 'finished') {
			if (sync)
				this._overnow();
			else if (!this._noting) {
				this._noting = true;
				Promise.resolve().then(() => { this._noting = false; if (this._state() === 'finished') this._overnow(); });
			}
		} else if (this._over.done) {
			this._over = promise();
			this._told = 0;
		}
	}
	_overnow() {
		if (this._over.done)
			return;
		this._over.done = true;
		this._over.ok(this);
		EVENTS.push([this._line instanceof DocumentTimeline && this._start !== null ? this._start + this._end() / (this._rate || 1) : null, this,
			new AnimationPlaybackEvent('finish', {currentTime: this._out(this._time()), timelineTime: this._line ? this._line.currentTime : null}), 0]);
		atframe();
	}
	_said() {}
	_events() {}
	_own() {}
	// whether it has an effect now, or will
	_ineffect() { return this._effect !== null && this._effect._at(this._time())[1] !== null; }
	_current() {
		if (!this._effect)
			return false;
		const [ph] = this._effect._at(this._time());
		return this._scrolled() && (this._state() !== 'idle' || this._task !== null) || ph === 'active' || ph === 'before' && this._rate > 0 || ph === 'after' && this._rate < 0 || ph !== 'idle' && this._scrolled();
	}
	_leave() {
		if (this._key !== null) {
			const k = this._key, s = BYTARGET.get(k);
			this._key = null;
			if (s && s.delete(this)) {
				if (!s.size)
					BYTARGET.delete(k);
				fxsync(k);
			}
		}
	}
	// what it shows told to the style engine, and it kept in the lists it is to be in
	_sync() {
		const e = this._effect, k = e && e._target ? keyof(e) : null, on = this._current() || this._ineffect() || this._scrolled() && (this._task !== null || this._start !== null || this._hold !== null);
		if (k !== this._key || !on)
			this._leave();
		if (k !== null && on) {
			this._key = k;
			let s = BYTARGET.get(k);
			if (!s)
				BYTARGET.set(k, s = new Set());
			s.add(this);
			fxsync(k);
		}
		if (this._state() === 'running' && this._task === null && this._line !== null)
			(LIVE.add(this), atframe());
		else if (this._state() === 'finished' && this._scrolled() && this._auto)
			LIVE.add(this);	// (scrolled back, it runs again)
		else if (this._state() !== 'running')
			LIVE.delete(this);
	}
	// the record of it (style.b's fxdecls), or ''
	_record() {
		const e = this._effect, name = this._name(), comp = e._comp;
		if (this._scrolled() && !this._byhand()) {
			const t = e._t;
			return ['L', name, this._line._css(), this._r0, this._r1, this._hold !== null ? this._hold : '', this._rate, t.duration === 'auto' ? 'auto' : t.duration / 1000, t.delay / 1000,
				t.iterations === Infinity ? 'infinite' : t.iterations, t.direction, t.fill, comp, this._ease()].join(FLD);
		}
		const [, p, , left] = e._at(this._time());
		return p === null ? '' : ['A', name, p, left ? 1 : 0, comp, this._ease()].join(FLD);
	}
	_name() { return 'wa ' + this._effect._n; }
	_ease() { return ''; }
	_kf() {
		const e = this._effect;
		return `@keyframes "wa ${e._n}" {` + e._framed().map((f) =>
			`${f.offset instanceof RangeOffset ? this._byhand() && this._place(f.offset) !== null ? +(this._place(f.offset) * 100).toFixed(6) + '%' : f.offset : +(f.computed * 100).toFixed(6) + '%'} {` + [...f.props].sort(([a], [b]) => kforder(a) - kforder(b)).map(([c, v]) => `${c}: ${v};`).join(' ') +
			` animation-timing-function: ${f.easing};` + (f.composite !== 'auto' ? ` animation-composition: ${f.composite};` : '') + '}').join(' ') + '}';
	}
}
handlerprops(Animation.prototype, ['finish', 'cancel', 'remove']);
// where a property stands in a script's keyframe, the later winning
// (Web Animations 1 5.3.3): shorthands before longhands, those by the
// flow before the others
const kforder = (c) => (longsof(c).length > 1 ? 0 : 2) + (/(^|-)(block|inline)(-|$)/.test(c) ? 0 : 1);
const longsof = (c) => { const d = cssprop(c); return d && d.long ? d.long : [c]; };

const keyof = (e) => idof(e._target) + (e._pe || '');
// composite order (Web Animations 1 §5.4.2, CSS Transitions 2, CSS Animations 2)
function order(a, b) {
	const c = (x) => x instanceof CSSTransition && ownerof(x) ? 0 : x instanceof CSSAnimation && x._owner ? 1 : 2;
	if (c(a) !== c(b))
		return c(a) - c(b);
	if (c(a) === 2)
		return a._n - b._n;
	if (ownerof(a) !== ownerof(b)) {
		const [i, p] = split(ownerof(a)), [j, q] = split(ownerof(b));
		if (i !== j)
			return i === 0 || j === 0 ? i - j : wrap(i).compareDocumentPosition(wrap(j)) & 4 ? -1 : 1;
		const w = (s) => s === '' ? 0 : s === '::marker' ? 1 : s === '::before' ? 2 : s === '::after' ? 4 : 3;
		return w(p) - w(q) || (p < q ? -1 : p > q ? 1 : 0);
	}
	if (c(a) === 0)
		return a._gen - b._gen || (a._prop < b._prop ? -1 : a._prop > b._prop ? 1 : 0);
	return a._index - b._index;
}
let told = false;	// (as its events are sorted a transition that has finished is still its element's)
const ownerof = (x) => x._owner || told && x._ownerwas || null;
function split(k) { const m = /^(\d+)(.*)$/.exec(k); return [+m[1], m[2]]; }

let syncing = false;
const STACKING = /^(opacity|filter|backdrop-filter|mix-blend-mode|clip-path|transform|translate|rotate|scale)$/;
let syncs = null;	// those to be, once many have been looked at (batched)
function batched(f) {
	if (syncs !== null)
		return f();
	(syncs = new Set(), lines = new Map());
	try { f(); } finally {
		const l = syncs;
		syncs = null;
		for (const k of l)
			fxsync(k);
		lines = null;
	}
}
function fxsync(k, only) {
	if (syncs !== null && only === undefined) {
		syncs.add(k);
		return;
	}
	const [i, pe] = split(k), s = BYTARGET.get(k);
	if (!N.live(i))
		return;
	const l = s ? [...s] : [];
	if (only && !l.includes(only))
		l.push(only);
	l.sort(order);
	const fx = [], kf = [];
	const upto = only ? l.indexOf(only) : -1;	// (those above the one committed are no part of it)
	for (const a of upto >= 0 ? l.slice(0, upto + 1) : l) {
		if (a._replaced === 'removed' && !a._force)
			continue;
		const r = a._record();
		if (r === '') {
			// not in effect, and current: it makes the stacking context
			// will-change of what it moves would (Web Animations 1 §5.7)
			if (a._current()) {
				const ps = a._effect._framed().flatMap((f) => [...f.props.keys()]);
				if (ps.some((p) => STACKING.test(p)))
					fx.push('W' + FLD + (ps.some((p) => STACKING.test(p) && !/^(transform|translate|rotate|scale)$/.test(p)) ? 1 : 0));
			}
			continue;
		}
		fx.push(r);
		if (r.startsWith('A' + FLD + 'wa ') || r.startsWith('L' + FLD + 'wa '))
			kf.push(a._kf());
	}
	put(i, '\0kf' + pe, kf.join('\n'));
	put(i, '\0fx' + pe, fx.join(REC));
}
function put(i, name, v) {
	const was = N.attr(i, name);
	if (v === '' ? was !== null : was !== v) {
		const g = N.gen();
		v === '' ? N.delattr(i, name) : N.setattr(i, name, v);
		if (g === namedat)	// (no trigger is another's for that)
			namedat = N.gen();
	}
}

// ---- style sheets' animations and transitions ----

class CSSAnimation extends Animation {
	constructor(key, name) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super(null, document.timeline);
		hidden(this, {_named: name, _owner: null, _index: 0, _paused: false, _spec: null, _over1: {}, _phase: ['idle', null], _tf: 'ease', _ownframes: false, _playset: false, _off: false});
	}
	get animationName() { return this._named; }
	_name() { return this._ownframes || !this._owner ? super._name() : this._named; }
	_ease() { return this._ownframes ? '' : this._tf; }
	_said() { this._playset = true; this._off = false; }	// play() or pause() called: animation-play-state no longer says
	_own(o) { for (const k in timingof(o)) this._over1[k] = true; }
	_cancelled(t) { this._off = true; this._events('cancel', t); }
	_events(how, t) { cssevents(this, 'animation', how, t); }
}
class CSSTransition extends Animation {
	constructor(key, prop) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super(null, document.timeline);
		hidden(this, {_prop: prop, _owner: null, _gen: 0, _phase: ['idle', null], _from: '', _to: '', _ownframes: false});
	}
	get transitionProperty() { return this._prop; }
	_record() {
		const e = this._effect;
		if (this._ownframes || !this._owner || !e || !e._trans)
			return super._record();
		const [, p] = e._at(this._time());
		return p === null ? '' : ['T', this._prop, this._from, this._to, p].join(FLD);
	}
	_cancelled(t) { this._events('cancel', t); }
	_events(how, t) { cssevents(this, 'transition', how, t); }
}
const EVENTS = [];	// to dispatch at the next frame: [scheduled time, animation, event, order, target]
function csstell(a, kind, type, elapsed, at) {
	const e = a._effect || a._last, [i, pe] = a._owner ? split(a._owner) : [0, e && e._pe], el = i ? wrap(i) : e && e._target;
	if (!el)
		return;
	const o = {bubbles: true, elapsedTime: Math.max(0, elapsed) / 1000, pseudoElement: pe || '', animation: a};
	if (kind === 'animation')
		o.animationName = a._named;
	else
		o.propertyName = a._prop;
	const C = kind === 'animation' ? AnimationEvent : TransitionEvent;
	EVENTS.push([at, a, new C(kind + type, o), 1, el]);
	atframe();
}
// the events between one look and the next (CSS Animations 2 §4.4, Transitions 2 §6.1)
function cssevents(a, kind, how, t) {
	const e = a._effect, [was, it0] = a._phase;
	if (how === 'cancel') {
		if (was !== 'idle' && was !== 'after') {
			const act = e ? t - e._t.delay : 0;
			csstell(a, kind, 'cancel', e && t !== null ? Math.max(0, Math.min(act, e._active())) : 0, !flushing && a._line instanceof DocumentTimeline ? a._line.currentTime : null);
		}
		a._phase = ['idle', null];
		return;
	}
	const time = a._time();
	if (!e && kind !== 'animation')
		return;
	if (!e) {	// (with no effect: before 0, or after)
		if (a._task !== null)
			return;
		const ph = time === null ? 'idle' : time < 0 ? 'before' : 'after';
		a._phase = [ph, it0];
		if (ph === 'after' && (was === 'idle' || was === 'before'))
			csstell(a, kind, 'start', 0, null);
		if (ph === 'after' && was !== 'after' || ph === 'before' && was === 'active')
			csstell(a, kind, 'end', 0, null);
		return;
	}
	let [ph, , k] = e._at(time);
	if (kind === 'transition' && a._task !== null)
		ph = ph === 'idle' ? 'idle' : 'before';
	if (kind === 'animation' && a._task !== null)
		return;
	a._phase = [ph, k === null ? it0 : k];
	const d = e._t.delay, act = e._active();
	const at = (l) => a._start === null || !a._rate ? null : a._start + l / a._rate;
	const start = Math.max(Math.min(-d, act), 0), end = Math.max(Math.min(e._end() - d, act), 0);
	const say = (type, el, l) => csstell(a, kind, type, el, at(l));
	if (kind === 'animation') {
		if ((was === 'idle' || was === 'before') && ph === 'active')
			say('start', start, d);
		else if ((was === 'idle' || was === 'before') && ph === 'after')
			(say('start', start, d), say('end', end, d + act));
		else if (was === 'active' && ph === 'before')
			say('end', start, d);
		else if (was === 'active' && ph === 'active' && k !== it0)
			say('iteration', e._dur() * (Math.max(it0, k) - e._t.iterationStart), d + e._dur() * k);
		else if (was === 'active' && ph === 'after')
			say('end', end, d + act);
		else if (was === 'after' && ph === 'active')
			say('start', end, d + act);
		else if (was === 'after' && ph === 'before')
			(say('start', end, d), say('end', start, d));
		return;
	}
	if (was === 'idle' && ph !== 'idle') {
		say('run', start, 0);
		if (ph === 'active' || ph === 'after')
			say('start', start, d);
		if (ph === 'after')
			say('end', end, d + act);
	} else if (was === 'before' && ph === 'active')
		say('start', start, d);
	else if (was === 'before' && ph === 'after')
		(say('start', start, d), say('end', end, d + act));
	else if (was === 'active' && ph === 'after')
		say('end', end, d + act);
	else if (was === 'active' && ph === 'before')
		say('end', start, d);
	else if (was === 'after' && ph === 'active')
		say('start', end, d + act);
	else if (was === 'after' && ph === 'before')
		(say('start', end, d + act), say('end', start, d));
}

const CSSANIMS = new Map(), TRANSITIONS = new Map(), DONE = new Map();	// by target: its animations in order; its transitions by property; and those finished: what they went to
let transgen = 0;

// what the style engine says of one target's animations: its records,
// a field each: name, whether there are keyframes of it, duration
// (s, or auto), delay, timing function, count, direction, fill,
// paused, timeline, range start and end, composite
function setanims(k, text) {
	const [i, pe] = split(k), old = CSSANIMS.get(k) || [], el = wrap(i), l = [];
	const left = old.slice();
	const recs = text === '' ? [] : text.split(REC).map((r) => r.split(FLD));
	// (matched from the last, as of two of one name the later is the one kept)
	for (let j = recs.length - 1; j >= 0; j--) {
		const r = recs[j];
		if (r[1] !== '1')
			continue;
		let a = null;
		for (let m = left.length - 1; m >= 0 && !a; m--)
			if (left[m]._named === r[0])
				a = left.splice(m, 1)[0];
		l.unshift([a, r, j]);
	}
	for (const a of left)
		(a._disowned = true, a.cancel(), a._owner = null, a._leave());
	const res = [];
	for (let [a, r, j] of l) {
		const fresh = !a;
		if (fresh) {
			a = new CSSAnimation(KEY, r[0]);
			(a._owner = k, a._index = j);
			const e = new KeyframeEffect(el, null);
			e._pe = pe || null;
			e._css = () => sheetframes(a);
			e._anim = a;
			a._effect = e;
		}
		a._index = j;
		const e = a._effect;
		if (e && !a._ownfx) {
			const t = {duration: r[2] === 'auto' ? 'auto' : +r[2] * 1000, delay: +r[3] * 1000, iterations: r[5] === 'infinite' ? Infinity : +r[5], direction: r[6], fill: r[7]};
			for (const p in t)
				if (!a._over1[p])
					e._t[p] = t[p];
			if (!a._over1.easing)
				e._t.easing = 'linear';
			if (r[12] && !a._over1.composite)
				e._comp = COMPOSITES.includes(r[12]) ? r[12] : 'replace';
		}
		a._tf = r[4] || 'ease';
		if (!a._lineset && r[9] !== (a._spec ? a._spec[9] : 'auto')) {
			const line = r[9] === 'auto' ? document.timeline : r[9] === 'none' ? null : new NamedTimeline(el, r[9]);
			if (fresh)
				a._line = line;
			else
				a._setline(line);
		}
		if (!a._r0set)	// (what a script gave is not the style's again)
			a._r0 = r[10] || 'normal';
		if (!a._r1set)
			a._r1 = r[11] || 'normal';
		const paused = r[8] === '1', was = a._paused, trig = r[13] || '', had = a._spec ? a._spec[13] || '' : '';
		(a._spec = r, a._paused = paused);
		if (trig !== had && !a._off) {
			trig === '' ? TRIGGERED.delete(a) : TRIGGERED.set(a, null);
			triggersat = -1;
			if (trig !== '')
				atframe();
			else if (a._held && !paused)
				(a._held = false, a._play(false));
			if (fresh)
				a._held = true;
		}
		if (fresh) {
			paused || a._held ? a._wait('pause') : null;
			if (paused || a._held)
				a._hold = 0;
			else
				a._play(true);
		} else if (!a._playset && !a._off && !a._held && paused !== was) {
			if (paused) {
				if (a._state() !== 'paused') {
					if (a._task === 'play')
						a._task = null;
					a._wait('pause');
				}
			} else
				a._play(false);
			a._finish(false, false);
		} else
			a._finish(false, false);
		res.push(a);
	}
	if (res.length)
		(CSSANIMS.set(k, res), shownask = null);
	else
		(CSSANIMS.delete(k), shownask = null);
	for (const a of res)
		a._sync();
}
// the keyframes a style sheet has for a, computed (CSS Animations 2 §4.3)
function sheetframes(a) {
	let rule = null;
	const look = (rs) => {
		for (const r of rs)
			if (r instanceof CSSKeyframesRule) {
				if (r.name === a._named)
					rule = r;
			} else if (r.cssRules && !(r instanceof CSSStyleRule))
				look(r.cssRules);
	};
	for (const sh of document.styleSheets) {
		let rs;
		try { rs = sh.cssRules; } catch (x) { continue; }
		look(rs);
	}
	if (!rule)
		return [];
	const by = new Map(), all = new Set(), comp = a._effect && a._effect._comp || 'replace';
	const el = a._effect && a._effect._target;
	const frame = (o, ease, c, j) => {
		const key = o + ' ' + ease + ' ' + c, ro = o instanceof RangeOffset;
		if (!by.has(key))
			by.set(key, {offset: o, computed: ro ? a._place(o) : o, easing: ease, composite: c, props: new Map(), under: new Set(), first: j, at: ro ? 2 : o});
		else if (!ro)	// (those at one offset are in the order the rules have them)
			by.get(key).first = j;
		return by.get(key);
	};
	const rules = [...rule.cssRules], seen = new Map();
	for (let j = rules.length - 1; j >= 0; j--) {
		const r = rules[j], s = r.style;
		const ease = s.getPropertyValue('animation-timing-function') || a._tf, c = s.getPropertyValue('animation-composition') || 'auto';
		for (const kt of r.keyText.split(',')) {
			const f = frame(offsetof(kt), hasvars(ease) ? a._tf : commapieces(ease)[0], commapieces(c)[0], j), o = f.at === 2 ? f.offset + ' ' + f.easing : f.offset;
			const own = new Map();	// (one by the flow is the physical one it is here, the later of two that are one: css-logical animation-003)
			for (const p of s) {
				if (/^animation-/.test(p) || s.getPropertyPriority(p) !== '')
					continue;
				const q = el ? physical(p, idof(el)) : p;
				own.delete(q);
				own.set(q, s.getPropertyValue(p));
			}
			for (const [p, v] of own) {
				if (!seen.has(o))
					seen.set(o, new Set());
				if (seen.get(o).has(p))
					continue;
				seen.get(o).add(p);
				all.add(p);
				f.props.set(p, computedkf(el, p, v));
			}
		}
	}
	if (!all.size)
		return [];
	const fr = [...by.values()].sort((x, y) => x.at - y.at || x.first - y.first);
	// (one at a place of a range is an end, if it is there or past it)
	const has = (o) => { const s = new Set(); for (const f of fr) if (f.at !== 2 ? f.offset === o : f.computed === null ? f.offset.pct === o * 100 : o === 0 ? f.computed <= 1e-9 : f.computed >= 1 - 1e-9) for (const p of f.props.keys()) s.add(p); return s; };
	for (const o of [0, 1]) {
		const h = has(o), miss = [...all].filter((p) => !h.has(p));
		if (miss.length || !fr.some((f) => f.offset === o) && h.size === 0) {
			let f = fr.find((x) => x.offset === o && x.easing === a._tf && x.composite === 'auto');
			if (!f) {
				f = {offset: o, computed: o, easing: a._tf, composite: 'replace', props: new Map(), under: new Set(), made: true};
				const j = o === 0 ? 0 : fr.findIndex((x) => x.at === 2);
				j < 0 ? fr.push(f) : fr.splice(j, 0, f);
			}
			for (const p of miss)
				(f.props.set(p, el ? undercomputed(a, p) : ''), f.under.add(p));
		}
	}
	for (const f of fr)
		f.props = new Map([...f.props].sort(([x], [y]) => x < y ? -1 : 1));
	return fr;
}
function computedkf(el, p, v) {
	if (!el)
		return v;
	return v;
}
// a's frames without those, and what of them, no rule has
const saidframes = (l) => l.filter((f) => !f.made).map((f) => Object.assign({}, f, {props: new Map([...f.props].filter(([p]) => !f.under || !f.under.has(p)))}));
function undercomputed(a, p) {
	const v = N.computed(idof(a._effect._target), '\0underlying ' + (a._effect._pe || '') + ' ' + p);
	if (v !== '')
		return v;
	return N.computed(idof(a._effect._target), (a._effect._pe ? a._effect._pe + ' ' : '') + p);
}

// a value the style engine saw change that a transition is given for
function settrans(k, prop, from, to, dur, delay, tf, behaviour) {
	const [i, pe] = split(k);
	let m = TRANSITIONS.get(k);
	if (!m)
		(TRANSITIONS.set(k, m = new Map()), shownask = null);
	const cur = m.get(prop);
	const no = () => N.computed(i, '\0refused ' + pe + FLD + prop + FLD + to);
	if (cur && cur._to === to && cur._owner) {
		no();
		return;
	}
	// (what an animation has the value of now, a transition of it would not be seen: Chromium begins none)
	for (const a of BYTARGET.get(k) || [])
		if (!(a instanceof CSSTransition) && a._replaced !== 'removed' && a._ineffect() && a._effect._framed().some((f) => [...f.props.keys()].some((c) => longsof(c).includes(prop)))) {
			no();
			return;
		}
	const can = N.computed(i, '\0mixes ' + prop + FLD + from + FLD + to) === '1' || behaviour === 'allow-discrete' && N.computed(i, '\0mixes ' + prop + FLD + from + FLD + to) !== '-1';
	const end = () => { if (cur) (m.delete(prop), cur.cancel(), cur._owner = null, cur._leave()); };
	dur = Math.max(0, +dur * 1000);
	delay = +delay * 1000;
	if (from === to || !can || dur + delay <= 0) {
		end();
		no();
		return;
	}
	// (what only follows an ancestor's value, on its way from and to the
	// same, goes with it: its own would lag behind)
	if (!pe && flatup(i) && N.computed(i, '\0inherits ' + prop) === '1')
		for (let p = flatup(i); p && N.kind(p) === ELEMENT; p = flatup(p)) {
			const u = TRANSITIONS.get(String(p)), t = u && u.get(prop);
			if (t && t._from === from && t._to === to && t._gen === transgen) {
				end();
				no();
				return;
			}
		}
	let short = 1, back = from;
	if (cur) {
		if (cur._back === to) {
			// turned round on its way (Transitions 1 §3.1)
			const [, p] = cur._effect ? cur._effect._at(cur._time()) : [null, null];
			short = Math.min(1, Math.max(0, Math.abs((p === null ? 0 : p) * cur._short + 1 - cur._short)));
			back = cur._to;
			dur *= short;
			if (delay < 0)
				delay *= short;
		}
		end();
	}
	const a = new CSSTransition(KEY, prop);
	(a._owner = k, a._gen = transgen, a._from = from, a._to = to, a._short = short, a._back = back);
	const e = new KeyframeEffect(wrap(i), null);
	(e._pe = pe || null, e._trans = true, e._anim = a);
	Object.assign(e._t, {duration: dur, delay, easing: tf || 'ease', fill: 'backwards'});
	e._css = () => [0, 1].map((o) => ({offset: o, computed: o, easing: 'linear', composite: 'auto', props: new Map([[prop, o ? to : from]])}));
	a._effect = e;
	m.set(prop, a);
	a._play(true);
	a._sync();
}

// ---- triggers (Animation Triggers 1) ----

// A trigger is tripped once its timeline is in one range, and is so till
// it is out of another; each time it does something to the animations it
// has.  A style sheet's are found by their names, at each frame.
const TRIGGERED = new Map();	// a style's animation with animation-trigger: the trigger it has, and whether that was tripped
const TRIGGERS = new Set();	// a script's that have animations
const ACTIONS = ['none', 'play', 'play-once', 'play-forwards', 'play-backwards', 'pause', 'reset', 'replay'];
function disarm(a) {
	TRIGGERED.delete(a);
	if (a._trigger)
		a._trigger.removeAnimation(a);
}
function act(a, what) {
	const held = a._held, set = a._playset, st = a._state(), plays = what.startsWith('play') || what === 'replay';
	if (what === 'none' || a._owner && a._off)
		return;
	a._held = false;
	if (plays && a._paused && !set)	// (animation-play-state is as it was: it plays when that lets it)
		return;
	const r = a._effectrate(), turn = what === 'play-forwards' && r < 0 || what === 'play-backwards' && r > 0;
	if (turn)
		a._next = -r;
	if (what === 'replay')
		a.currentTime = 0;
	else if (st === 'finished' && !turn && what !== 'reset' && !held)
		return;
	if (plays)
		(a._play(held || !turn), a._sync());
	else
		a.pause();
	if (what === 'reset')
		(a.currentTime = 0, a._held = true, a._events('', null));
	if (set !== undefined)
		a._playset = set;
}
// whether timeline t of element el is in range r, or, null, is nowhere
// (to half a pixel, which what is scrolled to is rounded to)
function within(el, t, r) {
	const l = lineof(el, t, r);
	if (!l || l.at === null)
		return null;
	const e = l.kind === 'view' && l.till > l.from ? 0.5 / (l.till - l.from) : 1e-9;
	return l.at >= l.r0 - e && l.at <= l.r1 + e;
}
// a trigger's next state, now being tripped or not (null: neither yet)
function tripped(was, el, t, on, active) {
	if (t === 'auto')
		return true;
	const now = t === 'none' ? null : within(el, t, was ? active : on);
	return now === null ? was : was || now ? now : was;
}
class AnimationTrigger {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_anims: new Map(), _on: null});
	}
	addAnimation(a, on, off = 'none') {
		if (arguments.length < 2)
			throw new TypeError("Failed to execute 'addAnimation' on 'AnimationTrigger': 2 arguments required.");
		if (!(a instanceof Animation))
			throw new TypeError("Failed to execute 'addAnimation' on 'AnimationTrigger': parameter 1 is not of type 'Animation'.");
		(on = enumof(on, ACTIONS, 'AnimationTriggerBehavior'), off = enumof(off, ACTIONS, 'AnimationTriggerBehavior'));
		flushfor(a);
		if (a._trigger && a._trigger !== this || TRIGGERED.has(a))
			throw domerr('NotSupportedError', 'The animation has a trigger already.');
		(a._trigger = this, this._anims.set(a, [on, off]), TRIGGERS.add(this));
		if (a._state() === 'idle') {
			const set = a._playset;
			a._held = true;
			a.pause();
			if (set !== undefined)
				a._playset = set;
		}
		this._on = this._look();
		if (this._on)
			act(a, on);
		atframe();
	}
	removeAnimation(a) {
		if (this._anims.delete(a))
			a._trigger = null;
		if (!this._anims.size)
			TRIGGERS.delete(this);
	}
	getAnimations() { return [...this._anims.keys()]; }
	_look() { return this._on; }
}
class TimelineTrigger extends AnimationTrigger {
	constructor(l = []) {
		super(KEY);
		l = [...l];
		if (l.length > 1)
			throw new TypeError("Failed to construct 'TimelineTrigger': more than one range is not supported.");
		hidden(this, {_l: Object.freeze(l.map((o) => {
			o = o || {};
			const t = o.timeline === undefined ? document.timeline : o.timeline;
			if (t !== null && !(t instanceof AnimationTimeline))
				throw new TypeError("Failed to construct 'TimelineTrigger': Failed to convert value to 'AnimationTimeline'.");
			const said = (k, d) => o[k] === undefined ? d : typeof o[k] === 'object' ? rangeend(o[k], k.endsWith('End')) : str(o[k]);
			const r = {timeline: t, activationRangeStart: said('activationRangeStart', 'normal'), activationRangeEnd: said('activationRangeEnd', 'normal'), activeRangeStart: said('activeRangeStart', 'auto'), activeRangeEnd: said('activeRangeEnd', 'auto')};
			for (const e of ['Start', 'End']) {	// (each is as the other, if that alone is given)
				const on = 'activationRange' + e, in1 = 'activeRange' + e;
				for (const k of [on, in1])
					if (!/^(?:normal|auto)$/.test(r[k]))
						rangeend(r[k], e === 'End');
				if (r[in1] === 'auto' && r[on] !== 'normal')
					r[in1] = r[on];
				else if (r[on] === 'normal' && r[in1] !== 'auto')
					r[on] = r[in1];
			}
			return r;
		}))});
	}
	get ranges() { return this._l; }
	_look() {
		const r = this._l[0];
		if (!r)
			return this._on;
		const t = r.timeline, el = t instanceof ViewTimeline ? t._subj : t instanceof ScrollTimeline ? t._src : null, n = (s) => s === 'auto' ? 'normal' : s;
		if (t instanceof DocumentTimeline)
			return true;
		return el && el.isConnected ? tripped(this._on, el, t._css(), r.activationRangeStart + ' ' + r.activationRangeEnd, n(r.activeRangeStart) + ' ' + n(r.activeRangeEnd)) : this._on;
	}
}
// the elements with triggers, by name, and those whose trees are scopes of names
let named = null, namedat = -1;
const NAMEDON = new Map();	// 'element name' -> whether it is tripped
function triggernames() {
	if (named && namedat === N.gen())
		return named;
	named = {by: new Map(), scopes: new Map()};
	for (const e of N.descendants(1, 'name', '*')) {
		const s = N.computed(e, 'trigger-scope'), t = N.computed(e, 'timeline-trigger-name');
		if (s && s !== 'none')
			named.scopes.set(e, s === 'all' ? null : new Set(commapieces(s)));
		if (t && t !== 'none')
			commapieces(t).forEach((n, j) => {
				if (n === 'none')
					return;
				if (!named.by.has(n))
					named.by.set(n, new Map());
				named.by.get(n).set(e, j);
			});
	}
	namedat = N.gen();
	for (const k of NAMEDON.keys()) {
		const m = /^(\d+) (.*)$/.exec(k), l = named.by.get(m[2]);
		if (!l || !l.has(+m[1]))
			NAMEDON.delete(k);
	}
	return named;
}
// the element whose trigger of name n element i's animation has: one round
// it, or the last there is in its scope
function triggerof(i, n) {
	const {by, scopes} = triggernames(), l = by.get(n), scopes1 = (e) => scopes.has(e) && (scopes.get(e) === null || scopes.get(e).has(n));
	const scope = (e) => { while (e && !scopes1(e)) e = flatup(e); return e || 0; };
	if (!l)
		return 0;
	let e = i;
	for (; e; e = flatup(e)) {
		if (l.has(e))
			return e;
		if (scopes1(e))
			break;
	}
	let r = 0;
	for (const x of l.keys())
		if (scope(x) === (e || 0))
			r = x;
	return r;
}
// (nothing scrolled and nothing changed but what is animated, they are
// as they were, or all but: that is looked at now and then)
let triggersat = -1;
function triggers() {
	const l = [], c = N.now();
	if (triggersat >= 0 && c - triggersat < 100 && (namedat === N.gen() || !TRIGGERED.size))
		return;
	triggersat = c;
	for (const t of TRIGGERS) {
		const was = t._on;
		if ((t._on = t._look()) !== was)
			for (const [a, w] of t._anims)
				l.push([a, w[t._on ? 0 : 1]]);
	}
	const seen = new Set();
	for (const [a, had] of TRIGGERED) {
		const [n, on, off] = a._spec[13].split(' '), e = a._owner ? triggerof(split(a._owner)[0], n) : 0, k = e + ' ' + n;
		if (!e) {
			TRIGGERED.set(a, null);
			continue;
		}
		if (!seen.has(k)) {
			seen.add(k);
			const j = named.by.get(n).get(e), v = (p) => { const x = commapieces(N.computed(e, 'timeline-trigger-' + p)); return x[j % x.length]; }, norm = (s) => s === 'auto' ? 'normal' : s;
			const r0 = v('activation-range-start'), r1 = v('activation-range-end'), x0 = v('active-range-start'), x1 = v('active-range-end');
			NAMEDON.set(k, tripped(NAMEDON.has(k) ? NAMEDON.get(k) : null, wrap(e), v('source'), r0 + ' ' + r1, (x0 === 'auto' ? r0 : x0) + ' ' + (x1 === 'auto' ? r1 : x1)));
		}
		const now = NAMEDON.get(k), was = had && had[0] === k ? had[1] : null;
		TRIGGERED.set(a, [k, now]);
		if (now !== was)
			l.push([a, now ? on : was ? off || 'none' : 'none']);
	}
	if (!TRIGGERED.size)
		named = null;
	for (const [a, w] of l)
		try { act(a, w); } catch (x) { report(x); }
}

// ---- each frame ----

// the styles as they now are, and what the engine says of them; nothing
// where no style of the page has said anything of the kind
let moving = false, flushing = false, flushed = -1;
const motions0 = () => N.computed(1, '\0motion') === '1';
const motions = () => N.computed(1, '\0motions').split('\x1d').slice(0, -1);
function motion() {
	if (flushing || !moving && !(moving = motions0()))
		return;
	const g = N.gen(), c = clock();
	if (g === flushed && c === fxtime && !byhand())
		return;
	flushing = true;
	try {
		tick(c);
		for (let k = 0; k < 6; k++) {
			const l = motions();
			if (!l.length)
				break;
			transgen++;
			for (const s of l) {
				const j = s.indexOf(REC), h = s.slice(0, j), r = s.slice(j + 1);
				if (h[0] === 'A')
					setanims(h.slice(1), r);
				else if (h[0] === 'T')
					settrans(h.slice(1), ...r.split(FLD));
				else if (h[0] === 'C') {
					const m = TRANSITIONS.get(h.slice(1)), a = m && m.get(r);
					if (a)
						(m.delete(r), a.cancel(), a._owner = null, a._leave());
				}
			}
		}
		gone();
		flushed = N.gen();
	} finally {
		flushing = false;
	}
}
// those whose elements are shown no longer
let shownask = null;	// gone's question, while the two maps have the keys it was made for
function gone() {
	if (!CSSANIMS.size && !TRANSITIONS.size)
		return;
	// (asked of all of them at once: a page may have hundreds, and this is at each reading of a style)
	if (shownask === null) {
		const l = new Set();
		for (const M of [CSSANIMS, TRANSITIONS])
			for (const k of M.keys())
				l.add(split(k)[0]);
		shownask = '\0unshown ' + [...l].join(' ');
	}
	const r = N.computed(1, shownask);
	if (r === '')
		return;
	const no = new Set(r.split(' ').map(Number));
	shownask = null;
	for (const M of [CSSANIMS, TRANSITIONS])
		for (const [k, v] of M) {
			const [i] = split(k);
			if (N.live(i) && !no.has(i))
				continue;
			// (one whose own animation has it not shown goes on: Display 4 2.9)
			if (N.live(i) && M === CSSANIMS && v.some((a) => a._effect && a._effect._framed().some((f) => f.props.has('display')))) {
				const p = N.parent(i);
				if (p && !(N.kind(p) === ELEMENT && N.computed(1, '\0unshown ' + p) !== ''))
					continue;
			}
			(M.delete(k), shownask = null);
			if (M === CSSANIMS && N.live(i))	// (shown again, they begin again)
				N.computed(i, '\0refused ' + REC + split(k)[1]);
			for (const a of v.values())
				(a.cancel(), a._owner = null, a._leave());
		}
}
function flushfor(a) {
	if (!flushing && a._owner)	// (a script's own is as the script has it)
		motion();
}
let fxtime = null;
const byhand = () => { for (const a of LIVE) if (a._byhand()) return true; return false; };	// (where they are moves as something is scrolled)
function tick(c) {	// what each running one shows, at time c
	if (c === fxtime && !byhand())
		return;
	fxtime = c;
	batched(ticked);
}
// whether a, a style sheet's, stands still for what content-visibility skips (Contain 2 4.4)
const stilled = (a) => !!a._owner && !!a._effect && !!a._effect._target && cvskips(idof(a._effect._target)) !== 0;
function ticked() {
	const ks = new Set();
	for (const a of LIVE) {
		if (stilled(a))
			continue;
		if (a._auto && a._task === null)
			a._align();
		a._finish(false, false);
		if (a._state() !== 'running')
			a._sync();
		else if (a._key !== null)
			ks.add(a._key);
		else if (a._ineffect())
			a._sync();
	}
	for (const k of ks)
		fxsync(k);
}
// whether a is of an element the parser has not come to, as far as its
// scripts know: it begins once it has (the page is parsed whole before
// they run)
const tocome = (a) => loading && !!lastparsed && !!a._owner && !!a._effect && !!a._effect._target && idof(a._effect._target) > lastparsed && idof(a._effect._target) < parsedto;
let spent = 0;	// how long the last frame's took, that they take no more than a part of the time
// those that began at this frame are told to be ready once it is done, as
// Chromium has it: what waits for a frame after that has the next one
let READIED = null;
function readied() {
	const l = READIED;
	READIED = null;
	for (const f of l || [])
		f();
}
function animframe() {
	if (TRIGGERED.size || TRIGGERS.size) {
		motion();
		triggers();
	}
	const t0 = N.now();	// (not the wait for the page to be painted, which asking where things are is)
	motion();
	const c = clock();
	if (PENDING.size) {
		const l = [...PENDING].filter((a) => !tocome(a));
		READIED = READIED || [];
		batched(() => {
			for (const a of l)
				a._begin(a._now());
			for (const a of new Set([...l, ...LIVE]))
				a._sync();
		});
	}
	tick(c);
	for (const M of [CSSANIMS, TRANSITIONS])
		for (const [k, v] of M)
			for (const a of [...v.values()]) {
				if (stilled(a))
					continue;
				a._events('', null);
				if (M === TRANSITIONS && a._state() === 'finished' && a._phase[0] === 'after') {
					v.delete(a._prop);
					(a._ownerwas = a._owner, a._owner = null, a._leave());
					if (!v.size)
						(M.delete(k), shownask = null);
				}
			}
	replaced();
	N.drain();	// (those that have finished told, then their events: Web Animations 1 5.6)
	dispatchall();
	N.drain();	// (what they had said is done with before the frame's callbacks)
	spent = N.now() - t0;
}
// what a frame's own scripts made move begins with that frame, not the
// next: the next shows it on its way
function framed() {
	if (!moving)
		N.computed(1, '\0shown');	// (styled first: that says whether anything moves)
	motion();
	const l = [...PENDING].filter((a) => a._owner && a._task === 'play' && !a._scrolled());
	for (const a of l)
		a._begin(a._now());
	for (const a of l)
		(a._sync(), a._events('', null));
}
function dispatchall() {
	if (!EVENTS.length || loading)	// (a page's scripts are run when it is parsed whole: one further on may be to listen)
		return;
	const l = EVENTS.splice(0);
	told = true;
	// (by when; of those at once an animation's own before what its element is told: update-and-send-events)
	l.sort((a, b) => a[0] === b[0] ? a[0] === null ? 0 : a[3] - b[3] || order(a[1], b[1]) : a[0] === null ? -1 : b[0] === null ? 1 : a[0] - b[0]);
	told = false;
	for (const [, a, e, , el] of l)
		try { dispatch(el || a, trusted(e)); } catch (x) { report(x); }
}
// ones that others cover wholly, for good, go (Web Animations 1 §5.5)
const FLOWSIDES = {'horizontal-tb': ['top', 'right', 'bottom', 'left'], 'vertical-rl': ['right', 'bottom', 'left', 'top'], 'sideways-rl': ['right', 'bottom', 'left', 'top'],
	'vertical-lr': ['left', 'bottom', 'right', 'top'], 'sideways-lr': ['left', 'top', 'right', 'bottom']};
// longhand p of element i as the property of a side, if it is of an edge
// of the flow (CSS Logical 1)
function physical(p, i) {
	const m = /^(.*?)-?(block|inline)(?:-(start|end)(.*)|-size)$/.exec(p);
	if (!m || !element(i))
		return p;
	const w = N.computed(i, 'writing-mode'), s = FLOWSIDES[w] || FLOWSIDES['horizontal-tb'];
	if (m[3] === undefined)
		return (m[1] ? m[1] + '-' : '') + ((m[2] === 'inline') === (s === FLOWSIDES['horizontal-tb']) ? 'width' : 'height');
	const rtl = N.computed(i, 'direction') === 'rtl', end = m[3] === 'end';
	const side = m[2] === 'block' ? s[end ? 2 : 0] : s[end !== rtl ? 1 : 3];
	return m[1] === 'inset' ? side : `${m[1]}-${side}${m[4]}`;
}
function replaced() {
	for (const [k, s] of BYTARGET) {
		if (s.size < 2)
			continue;
		const l = [...s].filter((a) => !((a instanceof CSSAnimation || a instanceof CSSTransition) && a._owner)).sort(order),	// (one no style names any more is as a script's)
				 seen = new Set();
		const out = [];
		let any = false;
		for (let j = l.length - 1; j >= 0; j--) {
			const a = l[j], ps = new Set(a._effect._framed().flatMap((f) => [...f.props.keys()].flatMap(longsof)).map((p) => physical(p, split(k)[0])));
			const over = a._state() === 'finished' && a._replaced === 'active' && !a._scrolled();
			if (over && ps.size && [...ps].every((p) => seen.has(p))) {
				a._replaced = 'removed';
				any = true;
				out.unshift([a._line instanceof DocumentTimeline ? a._line.currentTime : null, a, new AnimationPlaybackEvent('remove', {currentTime: a.currentTime, timelineTime: a._line ? a._line.currentTime : null}), 0]);
			}
			if (a._ineffect() && a._state() === 'finished')
				for (const p of ps)
					seen.add(p);
		}
		EVENTS.push(...out);
		if (any)
			fxsync(k);
	}
}
const animating = () => [...PENDING].some((a) => !a._scrolled() || a._now() !== null) || EVENTS.length > 0 || [...LIVE].some((a) => !a._scrolled());

// ---- the elements' ----

function animsunder(test) {
	if (!moving)
		N.computed(1, '\0shown');	// (styled first: that says whether anything moves)
	motion();
	const r = new Set();
	for (const s of BYTARGET.values())
		for (const a of s)
			if (a._replaced !== 'removed' && a._effect && a._effect._target && test(a._effect) && (a._current() || a._ineffect()))
				r.add(a);
	return [...r].sort(order);
}
hidden(Element.prototype, {
	animate(kf, opts) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'animate' on 'Element': 1 argument required, but only 0 present.");
		const o = opts !== null && typeof opts === 'object' ? opts : {};
		if (o.timeline instanceof ScrollTimeline && o.iterations === Infinity)
			throw new TypeError("Failed to execute 'animate' on 'Element': Effect iterations must be finite when associated with a scroll timeline");
		const a = new Animation(new KeyframeEffect(this, kf, opts), o.timeline !== undefined ? o.timeline : document.timeline);
		if (o.id !== undefined)
			a.id = o.id;
		if (o.rangeStart !== undefined) a._r0 = rangeend(o.rangeStart, false);
		if (o.rangeEnd !== undefined) a._r1 = rangeend(o.rangeEnd, true);
		a._play(true);	// (and no style is made for it: what was changed before, this has the value of)
		a._sync();
		return a;
	},
	getAnimations(o) {
		const deep = !!(o && o.subtree), pe = o && o.pseudoElement !== undefined ? pseudoof(o.pseudoElement) : undefined;
		return animsunder((e) => e._target === this && (deep || (pe === undefined || pe === null ? e._pe === null : e._pe === pe)) || deep && this.contains(e._target) && e._target !== this);
	},
});
const rootanims = {getAnimations() { return animsunder((e) => e._target.isConnected && e._target.getRootNode() === this); }};
hidden(Document.prototype, rootanims);
hidden(ShadowRoot.prototype, rootanims);
let doctimeline = null;
defineProperty(Document.prototype, 'timeline', {get() { return doctimeline = doctimeline || new DocumentTimeline(); }, enumerable: true, configurable: true});
Animation.prototype[STRICTLATER] = ['ready', 'finished'];
for (const [C, n] of [[AnimationTimeline, 0], [DocumentTimeline, 0], [ScrollTimeline, 0], [ViewTimeline, 1], [AnimationEffect, 0], [KeyframeEffect, 1],
	[Animation, 0], [CSSAnimation, 0], [CSSTransition, 0], [AnimationTrigger, 0], [TimelineTrigger, 0]])
	(strict(C, n), strictops(C));
globals({AnimationTrigger, TimelineTrigger, AnimationTimeline, DocumentTimeline, ScrollTimeline, ViewTimeline, AnimationEffect, KeyframeEffect, Animation, CSSAnimation, CSSTransition, AnimationPlaybackEvent});
// what is asked of the page's styles and layout is asked of them as
// they move: where that is, first
for (const k of ['computed', 'box', 'elscroll', 'textrects', 'bbox', 'viewport']) {
	const f = N[k];
	N[k] = function (...a) {
		if (flushing || k === 'computed' && a[1].charCodeAt(0) === 0)
			return f.apply(N, a);
		if (moving)
			motion();
		const r = f.apply(N, a);
		if (moving || !motions0())
			return r;
		motion();
		return f.apply(N, a);
	};
}
