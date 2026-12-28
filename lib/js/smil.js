// The timing of an SVG's animation elements (SVG 2 §19, SMIL 3 §5):
// put into dom.js after svg.js.  A clock for each outermost <svg>, and
// for each element of it the times it may begin and end at, the interval
// it is in or was last in (cur) and the next (nxt).  What an element's
// attribute is at a moment is smil.b's to say, from the interval told it
// in the element's \0iv.  Without scripts smil.b works the times out
// itself.

const SMILTAGS = 'animate,set,animateTransform,animateMotion,animateColor';
const SMILEVENTS = new Set(['begin', 'end', 'repeat']);
const CLOCKS = new Map();	// an outermost svg's node to its clock
let smilon = false, smilwake = 0, smilgen = -1;
const perf = () => clock() / 1000;

// one time of a begin or end attribute: an offset, another's begin, end
// or repeat, or an event of an element, each with an offset
function smilspec(s) {
	s = s.trim();
	const t = smilclock(s.replace(/^([-+])\s+/, '$1'));
	if (!isNaN(t))
		return {at: t};
	const m = /^((?:\\.|[^\\+\s-]|-(?=[A-Za-z_]))+)\s*(?:([-+])\s*(\S+))?$/.exec(s);
	if (!m || s === 'indefinite')
		return null;
	const off = m[2] ? smilclock(m[3]) * (m[2] === '-' ? -1 : 1) : 0;
	if (isNaN(off))
		return null;
	const d = /^((?:\\.|[^\\.])+)\.(.+)$/.exec(m[1]), id = d ? d[1].replace(/\\(.)/g, '$1') : '', ev = (d ? d[2] : m[1]).replace(/\\(.)/g, '$1');
	if (d && (ev === 'begin' || ev === 'end'))
		return {id, sync: ev, off};
	const r = /^repeat\((\d+)\)$/.exec(ev);
	if (r)
		return {id, repeat: +r[1], off};
	return {id, event: ev, off};
}

class SmilTime {	// an animation element's times
	constructor(c, el) {
		(this.c = c, this.el = el, this.id = idof(el), this.cur = null, this.nxt = null, this.on = false, this.iter = 0, this.said = undefined, this.told = false);
		(this.begins = [], this.ends = [], this.heard = []);	// times: {v, by: what gave it, of: the interval}
		this.read();
	}
	_a(k) { const v = N.attr(this.id, k); return v === null ? '' : v.trim(); }
	key() { return ['begin', 'end', 'dur', 'repeatCount', 'repeatDur', 'restart', 'min', 'max'].map((k) => N.attr(this.id, k)).join('\n'); }
	read() {	// its attributes
		this.was = this.key();
		this.unhear();
		const specs = (k) => { const v = N.attr(this.id, k); return v === null ? null : v.split(';').map(smilspec).filter((x) => x); };
		this.bspec = specs('begin') || [{at: 0}];
		this.espec = specs('end');
		const kept = (l) => l.filter((x) => x.by !== 'attr');
		this.begins = kept(this.begins).concat(this.bspec.filter((x) => x.at !== undefined).map((x) => ({v: x.at, by: 'attr'})));
		this.ends = kept(this.ends).concat((this.espec || []).filter((x) => x.at !== undefined).map((x) => ({v: x.at, by: 'attr'})));
		this.hear();
		const d = this._a('dur'), n = this._a('repeatCount'), r = this._a('repeatDur');
		const t = d === 'indefinite' || d === 'media' || d === '' ? NaN : smilclock(d);
		this.dur = t > 0 ? t : Infinity;
		const rn = n === 'indefinite' ? Infinity : /^[-+]?[\d.]+(e[-+]?\d+)?$/i.test(n) && +n > 0 && isFinite(+n) ? +n : NaN;
		const rt = r === 'indefinite' ? Infinity : r ? smilclock(r) : NaN;
		let len = isNaN(rn) && !(rt > 0) ? this.dur : Math.min(isNaN(rn) || this.dur === Infinity ? Infinity : this.dur * rn, rt > 0 ? rt : Infinity);
		if (this.dur === Infinity && !(rt > 0))
			len = Infinity;
		this.len = len;
		const lo = smilclock(this._a('min')), hi = this._a('max') === 'indefinite' ? Infinity : smilclock(this._a('max'));
		(this.min = lo > 0 ? lo : 0, this.max = hi > 0 ? hi : Infinity);
		if (this.min > this.max)
			(this.min = 0, this.max = Infinity);
		const rs = this._a('restart');
		this.restart = rs === 'never' || rs === 'whenNotActive' ? rs : 'always';
	}
	base(x) { return x.id ? document.getElementById(x.id) : this.el.targetElement; }
	hear() {	// the events it waits for
		for (const [l, k] of [[this.bspec, 'begins'], [this.espec || [], 'ends']])
			for (const x of l)
				if (x.event) {
					const e = this.base(x), f = () => { this.at(k, this.c.now() + x.off, 'event'); };
					if (e)
						(e.addEventListener(x.event, f), this.heard.push([e, x, f]));
				}
	}
	unhear() { for (const [e, x, f] of this.heard) e.removeEventListener(x.event, f); this.heard = []; }
	misheard() {	// whether an element it waits for is another now
		let n = 0;
		for (const l of [this.bspec, this.espec || []])
			for (const x of l)
				if (x.event) {
					const e = this.base(x), h = this.heard[n];
					if (e) {
						if (!h || h[0] !== e)
							return true;
						n++;
					}
				}
		return n !== this.heard.length;
	}
	at(k, v, by, of = null) {	// another time it may begin or end at
		this[k].push({v, by, of});
		this.changed();
		smilsoon();
	}
	first(l, from, over) {	// the least of l not before from (or after it)
		let r = Infinity;
		for (const {v} of l)
			if ((over ? v > from : v >= from) && v < r)
				r = v;
		return r;
	}
	until(b, e) {	// the end of an interval from b that would end at e (SMIL 3 §5.4.5)
		const pad = this.min || this.max < Infinity;
		let len = Math.min(this.len, e - b);
		if (pad)
			len = Math.max(this.min, Math.min(this.max, len));
		return b + len;
	}
	open() { return (this.espec || []).some((x) => x.at === undefined) || this.espec === null; }
	next() {	// the interval after cur, if there is one (§5.4.5's getNextInterval)
		const p = this.cur;
		if (p && this.restart === 'never')
			return null;
		let from = p ? p.e : -Infinity, over = p !== null && p.b === p.e;
		for (let k = 0; k < 1000; k++) {
			const b = this.first(this.begins, from, over);
			if (b === Infinity)
				return null;
			let e = Infinity;
			if (this.espec !== null || this.ends.length) {
				e = this.first(this.ends, b, p !== null && p.e === b);
				if (e === Infinity && this.ends.length && !this.open())
					return null;
			}
			e = this.until(b, e);
			if (p || e > 0 || b === 0 && e === 0)
				return {b, e};
			(from = e, over = b === e);
		}
		return null;
	}
	changed() {	// its times have: the interval it is in ends elsewhere, or the next is another
		if (this.on) {
			const {b} = this.cur;
			let e = this.until(b, this.first(this.ends, b, this.left === b));
			if (this.restart === 'always')
				e = Math.min(e, this.first(this.begins, b, true));
			e = Math.max(e, this.c.t);
			if (e !== this.cur.e)
				(this.cur.e = e, this.tell(this.cur));
			return;
		}
		const n = this.next();
		if (n && this.cur && n.b < this.c.t && !this.nxt && n.b < this.cur.e)
			return;
		if (!n !== !this.nxt || n && (n.b !== this.nxt.b || n.e !== this.nxt.e)) {
			const o = this.nxt;
			if (n && o)
				(Object.assign(o, n), this.tell(o));
			else {
				this.nxt = n;
				if (n)
					this.tell(n);
			}
		}
	}
	tell(iv) {	// those that begin or end with it
		if (this.told || !this.id)
			return;
		const id = N.attr(this.id, 'id');
		if (!id)
			return;
		this.told = true;
		for (const o of this.c.list) {
			let any = false;
			for (const [l, k] of [[o.bspec, 'begins'], [o.espec || [], 'ends']])
				for (const x of l)
					if (x.sync && x.id === id) {
						const v = (x.sync === 'begin' ? iv.b : iv.e) + x.off, had = o[k].find((y) => y.of === iv && y.by === x);
						if (had) {
							if (had.v !== v)
								(had.v = v, any = true);
						} else if (v < Infinity)
							(o[k].push({v, by: x, of: iv}), any = true);
					}
			if (any)
				o.changed();
		}
		this.told = false;
	}
	repeated() {
		const id = N.attr(this.id, 'id');
		if (this.c.adding)	// (it was so before it was here)
			return;
		for (const o of this.c.list) {
			let any = false;
			for (const [l, k] of [[o.bspec, 'begins'], [o.espec || [], 'ends']])
				for (const x of l)
					if (x.repeat === this.iter && x.id === id)
						(o[k].push({v: this.c.t + x.off, by: x, of: this.cur}), any = true);
			if (any)
				o.changed();
		}
	}
	step() {	// when something next happens to it
		if (!this.on)
			return this.nxt ? this.nxt.b : Infinity;
		return Math.min(this.cur.e, this.dur < Infinity ? this.cur.b + this.dur * (this.iter + 1) : Infinity);
	}
	go() {	// and it does
		const t = this.c.t;
		if (!this.on) {
			(this.left = this.cur ? this.cur.e : null, this.cur = this.nxt, this.nxt = null, this.on = true, this.iter = 0);
			this.fire('begin');
			const e = this.cur.e;
			this.changed();
			if (this.cur.e !== e && this.cur.e < t)
				this.cur.e = t;
		} else if (t >= this.cur.e) {
			this.on = false;
			this.fire('end');
			const n = this.next();
			if (n)
				(this.nxt = n, this.tell(n));
		} else {
			this.iter++;
			this.repeated();
			this.fire('repeat');
		}
	}
	fire(t) { if (!this.c.seeking) this.c.queue(this, t); }
	put() {	// told to smil.b
		const s = this.cur ? this.cur.b + ' ' + (this.cur.e === Infinity ? '1e15' : this.cur.e) : '-';
		if (s !== this.said)
			(this.said = s, setattr(this.id, '\u0000iv', s));
	}
	reset() {
		(this.cur = null, this.nxt = null, this.on = false, this.iter = 0);
		const kept = (x) => x.by === 'attr' || x.by === 'script' || x.by === 'event';
		(this.begins = this.begins.filter(kept), this.ends = this.ends.filter(kept));
	}
}

class SmilClock {
	constructor(svg) { (this.svg = svg, this.id = idof(svg), this.t = -1, this.base = 0, this.from = null, this.paused = false, this.set = false, this.list = [], this.seeking = false, this.said = ''); }
	now() {
		if (this.paused || this.from === null)
			return this.base;
		if (STILL >= 0 && stopped !== null && !this.set)
			return STILL / 1000;
		return this.base + (perf() - this.from);	// (2 + p - p can be less than 2: set-animation-end-2)
	}
	put() {	// its time, for smil.b
		const s = this.paused || this.from === null || STILL >= 0 ? String(this.now()) : this.base + '@' + this.from;
		if (s !== this.said)
			(this.said = s, setattr(this.id, '\u0000svgtime', s));
	}
	move(t) {
		(this.base = t, this.from = this.from === null ? null : perf());
	}
	queue(a, t) { queuetask(() => { fire(a.el, t + 'Event', {}); }); }
	scan() {	// its elements as they now are
		const l = [...this.svg.querySelectorAll(SMILTAGS)].filter((e) => e instanceof SVGAnimationElement && smilshown(e)), had = new Map(this.list.map((a) => [a.id, a])), add = [];
		const old = this.list;
		this.list = l.map((e) => {
			let a = had.get(idof(e));
			if (a)
				had.delete(a.id);
			else
				(a = new SmilTime(this, e), add.push(a));
			return a;
		});
		for (const a of had.values()) {
			a.unhear();
			if (N.attr(a.id, '\u0000iv') !== null)
				setattr(a.id, '\u0000iv', '-');
		}
		for (const a of old)
			if (!had.has(a.id))
				if (a.key() !== a.was) {
					a.read();
					a.changed();
				} else if (a.heard.length || a.bspec.some((x) => x.event))
					if (a.misheard())
						(a.unhear(), a.hear());
		// (with an interval at once, that others begin with; then as the clock has it)
		for (const a of add)
			for (const o of this.list)
				if (o !== a)
					for (const iv of [o.cur, o.nxt])
						if (iv && [...a.bspec, ...(a.espec || [])].some((x) => x.sync && x.id === N.attr(o.id, 'id')))
							o.tell(iv);
		for (const a of add)
			if (!a.nxt && !a.cur)
				a.changed();
		return add;
	}
	late(add) {	// those come once it runs: where they would be, told of that alone
		if (!add.length || !(this.t > 0))
			return;
		const t = this.t;
		(this.seeking = true, this.adding = true);
		for (const a of add) {
			for (let k = 0; k < 5000 && a.step() <= t; k++)
				(this.t = a.step(), a.go());
			this.t = t;
		}
		(this.seeking = false, this.adding = false);
		for (const a of add)
			if (a.on)
				a.fire('begin');
	}
	run(to) {
		for (let k = 0; k < 5000; k++) {
			let a = null, t = Infinity;
			for (const x of this.list) {
				const s = x.step();
				if (s < t)
					(a = x, t = s);
			}
			if (!a || t > to)
				break;
			this.t = Math.max(this.t, t);
			a.go();
		}
		this.t = Math.max(this.t, to);
	}
	seek(t) {
		this.late(this.scan());
		const was = this.list.map((a) => [a, a.on, a.cur && a.cur.b]);
		if (t < this.t) {
			for (const a of this.list)
				a.reset();
			this.t = -1;
			for (const a of this.list)
				if (!a.nxt)
					a.changed();
		}
		(this.move(t), this.set = true, this.seeking = true);
		this.run(t);
		this.seeking = false;
		for (const [a, on, b] of was) {
			const same = on && a.on && a.cur.b === b;
			if (on && !same)
				a.fire('end');
			if (a.on && !same)
				a.fire('begin');
		}
	}
	next() {	// how long until there is something to do; 0: something moves
		let t = Infinity;
		const now = this.now();
		for (const a of this.list) {
			if (a.on && N.name(a.id) !== 'set' && a.cur.e > now && a.dur < Infinity)
				return 0;
			t = Math.min(t, a.step() - now);
		}
		return Math.max(t, 0.001);
	}
}
// what a <switch> or systemLanguage leaves out is not timed
function smilshown(e) {
	for (; e instanceof SVGElement; e = e.parentNode) {
		const l = N.attr(idof(e), 'systemLanguage');
		if (l !== null && !l.split(',').some((x) => /^en(-|$)/i.test(x.trim())))
			return false;
		if (N.attr(idof(e), 'requiredExtensions') === '')
			return false;
	}
	return true;
}
function clockof(el) {	// that of the outermost svg el is in
	let v = el instanceof SVGSVGElement ? el : el.ownerSVGElement;
	while (v && v.ownerSVGElement)
		v = v.ownerSVGElement;
	if (!v)
		return null;
	let c = CLOCKS.get(idof(v));
	if (!c)
		CLOCKS.set(idof(v), c = new SmilClock(v));
	return c;
}
const smilof = (el) => { const c = clockof(el), a = c && c.list.find((x) => x.el === el); return a || c && (c.scan(), c.list.find((x) => x.el === el)); };
const smilany = () => N.computed(1, '\0smils') !== '';	// whether the document has had an animation element

// each clock brought to now, and what is animated written for the page
function smiltick() {
	if (!smilany())
		return;
	const gen = N.gen();
	if (gen !== smilgen)
		for (const v of document.getElementsByTagName('svg'))
			if (v instanceof SVGSVGElement && !v.ownerSVGElement && v.querySelector(SMILTAGS))
				clockof(v);
	let wait = Infinity;
	for (const [i, c] of CLOCKS) {
		if (!c.svg.isConnected) {
			if (c.list.length) {
				for (const a of c.list)
					a.unhear();
				c.list = [];
			}
			continue;
		}
		if (smilon && c.from === null)
			c.from = perf();
		const add = gen !== smilgen || !c.list.length ? c.scan() : [], now = c.now();
		if (c.from !== null) {
			c.late(add);
			c.run(now);
			if (!c.paused)
				wait = Math.min(wait, c.next());
		}
		smilput(c);
	}
	N.computed(1, '\0smiltick ' + perf());
	smilgen = N.gen();
	if (STILL >= 0 && stopped !== null)
		return;
	if (wait === 0)
		atframe();
	else if (wait < Infinity) {
		TIMERS.delete(smilwake);
		smilwake = settimer(atframe, Math.min(wait * 1000, 1e9), [], false);
	}
}
function smilput(c) {
	c.put();
	for (const a of c.list)
		a.put();
}
function smilsoon() {
	if (!smilon)
		return;
	smilgen = -1;
	TIMERS.delete(smilwake);
	smilwake = settimer(smiltick, 0, [], false);
}
// the events it waits for heard, before its clock runs
function smilhear() {
	if (smilany())
		for (const v of document.getElementsByTagName('svg'))
			if (v instanceof SVGSVGElement && !v.ownerSVGElement && v.querySelector(SMILTAGS))
				clockof(v).scan();
}
function smilstart() {
	smilon = true;
	smiltick();
}

Object.defineProperties(SVGSVGElement.prototype, Object.getOwnPropertyDescriptors({
	setCurrentTime(t) {
		t = flt(t);
		const c = clockof(this);
		if (this.ownerSVGElement)
			return;
		if (c.from === null)	// (not begun)
			c.base = t;
		c.seek(t);
		smilput(c);
		N.computed(1, '\0smiltick ' + perf());
		smilsoon();
	},
	getCurrentTime() { return Math.max(0, Math.fround(clockof(this).now())); },
	pauseAnimations() {
		const c = clockof(this);
		if (!c.paused && !this.ownerSVGElement)
			(c.base = c.now(), c.paused = true, c.put());
	},
	unpauseAnimations() {
		const c = clockof(this);
		if (c.paused && !this.ownerSVGElement)
			(c.paused = false, c.move(c.base), smilsoon());
	},
	animationsPaused() { return clockof(this).paused; },
}));
Object.defineProperties(SVGAnimationElement.prototype, Object.getOwnPropertyDescriptors({
	beginElement() { this.beginElementAt(0); },
	endElement() { this.endElementAt(0); },
	beginElementAt(o) { o = flt(o); const a = smilof(this); if (a) a.at('begins', a.c.now() + o, 'script'); },
	endElementAt(o) { o = flt(o); const a = smilof(this); if (a && (a.on || a.nxt)) a.at('ends', a.c.now() + o, 'script'); },
	getStartTime() {
		const a = smilof(this), v = a && (a.on ? a.cur : a.nxt);
		if (!v)
			throw domerr('InvalidStateError', 'No current interval.');
		return Math.fround(v.b);
	},
	getCurrentTime() { const c = clockof(this); return c ? Math.fround(c.now()) : 0; },
}));
if (!INWORKER)
	svgidl('SVGAnimationElement');
for (const k of ['setCurrentTime', 'getCurrentTime', 'pauseAnimations', 'unpauseAnimations', 'animationsPaused'])
	defineProperty(SVGSVGElement.prototype, k, {enumerable: true});
