// Interest (HTML's interestfor attribute): what a button or a link is about,
// told when the pointer has rested on it, or the focus come to it, for its
// interest-delay-start, and shown if it is a popover; and told again, and
// hidden, once both have left the two for interest-delay-end.

class InterestEvent extends Event {
	constructor(type, o = {}) {
		if (arguments.length === 0)
			throw new TypeError("Failed to construct 'InterestEvent': 1 argument required, but only 0 present.");
		super(type, o);
		o = o || {};
		if (o.source !== undefined && o.source !== null && !(o.source instanceof Element))
			throw new TypeError("Failed to construct 'InterestEvent': member source is not of type Element.");
		hidden(this, {_source: o.source || null});
	}
	get source() { return sourcefor(this); }
}
Object.assign(G, {InterestEvent});
defineProperty(InterestEvent.prototype, Symbol.toStringTag, {value: 'InterestEvent', configurable: true});
for (const C of [HTMLButtonElement, HTMLAnchorElement, HTMLAreaElement, SVGTAGS.a || SVGElement])
	namedattr(C, 'interestForElement', 'interestfor');

// el is interested in target, or a timer will say so (gain) or no longer (lose)
let INTERESTS = [];	// {el, target, on, opened, timer, lose}, those that are the last first to be
const INTERESTAT = {hover: 0, focus: 0};	// where each was last
let quietfocus = false;	// the focus goes back to where it was: no interest is taken in it

function interesttarget(i) {
	const nm = N.name(i);
	if (N.attr(i, 'interestfor') === null || !(nm === 'button' && N.ns(i) === 0 || (nm === 'a' || nm === 'area') && (N.attr(i, 'href') !== null || N.attr(i, 'xlink:href') !== null)) || !connected(i) || nm === 'button' && wrap(i).matches(':disabled'))
		return 0;
	return reftarget((namedby(i, 'interestfor') || [])[0] || 0);
}
function interestedin(i) {	// what i is in that has an interest
	for (; i; i = flatup(i))
		if (N.kind(i) === ELEMENT && N.attr(i, 'interestfor') !== null && interesttarget(i))
			return i;
	return 0;
}
function interestmarks(...l) {
	for (const i of l) {
		for (const [m, yes] of [['\u0000interest-source', INTERESTS.some((s) => s.on && s.el === i)], ['\u0000interest-target', INTERESTS.some((s) => s.on && s.target === i)]])
			if (yes !== (N.attr(i, m) !== null))
				yes ? N.setattr(i, m, '') : N.delattr(i, m);
	}
}
function interestdelay(i, which) {
	const v = N.computed(i, 'interest-delay-' + which) || '';
	return v === 'normal' ? 500 : parseFloat(v) * (/ms$/.test(v) ? 1 : 1000) || 0;
}
function interesttimer(s, lose) {
	if (s.timer)
		s.timer.off = true;
	const t = s.timer = {off: false}, to = lose ? 0 : interesttarget(s.el);
	s.lose = lose;
	settimer(() => {
		if (t.off)
			return;
		s.timer = null;
		if (lose)
			loseinterest(s, true);
		else if (interesttarget(s.el) !== to)	// (given another meanwhile)
			interestoff(s);
		else
			gaininterest(s);
	}, interestdelay(s.el, lose ? 'end' : 'start'), [], false);
}
function interestoff(s) {
	if (s.timer)
		s.timer.off = true;
	s.timer = null;
	INTERESTS = INTERESTS.filter((x) => x !== s);
	s.on = false;
	interestmarks(s.el, s.target);
}
function gaininterest(s) {
	const t = interesttarget(s.el);
	if (!t || quietfocus) {
		interestoff(s);
		return;
	}
	for (const o of INTERESTS.slice())
		if (o !== s && o.on && o.target === t)
			loseinterest(o, true);
	s.target = t;
	const w = wrap(t), el = wrap(s.el);
	if (!fire(w, 'interest', {cancelable: true, composed: true, source: el}, InterestEvent) || !w.isConnected || interesttarget(s.el) !== t) {
		interestoff(s);
		return;
	}
	s.on = true;
	INTERESTS = [...INTERESTS.filter((x) => x !== s), s];
	interestmarks(s.el, t);
	if (popkind(t) !== null && !popshowing(t)) {
		showpopover(t, false, el);
		s.opened = popshowing(t);
	}
}
function loseinterest(s, cancelable) {
	if (!s.on || !INTERESTS.includes(s))
		return;
	const t = s.target;
	if (!fire(wrap(t), 'loseinterest', {cancelable, composed: true, source: wrap(s.el)}, InterestEvent))
		return;
	if (!INTERESTS.includes(s))
		return;
	const same = interesttarget(s.el) === t;
	interestoff(s);
	if (same && s.opened && popshowing(t))
		hidepopover(t, !cancelable, true, false, null);
}
function interesthidden(t, tell) {	// the popover t closes
	for (const s of INTERESTS.slice())
		if (s.target === t && s.on) {
			if (tell && interesttarget(s.el) === t)
				fire(wrap(t), 'loseinterest', {cancelable: false, composed: true, source: wrap(s.el)}, InterestEvent);
			interestoff(s);
		}
}
// the pointer (how: hover) or the focus is now at i, or nowhere
function interestat(how, i) {
	for (let d; i && (d = framedoc(i)); )	// (in a frame: on it, as far as its page is asked)
		i = FRAMEDOCS.get(d).el;
	const was = INTERESTAT[how];
	INTERESTAT[how] = i;
	if (was === i || quietfocus)
		return;
	const el = i ? interestedin(i) : 0;
	// in what it is about too, or what something in that is about
	const in1 = (p, s, seen = [s]) => p && (flatin(p, s.el) || s.on && (flatin(p, s.target) ||
		INTERESTS.some((q) => q.on && !seen.includes(q) && flatin(q.el, s.target) && (seen.push(q), in1(p, q, seen)))));
	for (const s of INTERESTS.slice()) {
		if (in1(i, s)) {
			if (s.timer && s.lose) {
				s.timer.off = true;
				s.timer = null;
			}
		} else if (in1(was, s)) {
			if (s.on)
				s.timer && s.lose || interesttimer(s, true);
			else
				interestoff(s);
		}
	}
	if (el && !(was && connected(was) && flatin(was, el)) && !INTERESTS.some((s) => s.el === el)) {
		const s = {el, target: 0, on: false, opened: false, timer: null, lose: false};
		INTERESTS.push(s);
		interesttimer(s, false);
	}
}
function interestescape() {	// Escape: there is no interest in anything; whether there was
	const l = INTERESTS.filter((s) => s.on).reverse();
	for (const s of l)
		loseinterest(s, false);
	for (const s of INTERESTS.slice())
		if (!s.on)
			interestoff(s);
	return l.length > 0;
}
