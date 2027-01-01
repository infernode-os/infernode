// touch.js - fingers on the page: pointers of type touch (Pointer Events
// 4) and Touch Events
//
// Each finger is a pointer of its own, whose events go to what it came
// down on until it is lifted (implicit capture, 4.1.3.4), and a touch in
// the lists of every touch event meanwhile.  Unless the page takes a
// finger for itself (preventDefault, touch-action), moving it scrolls and
// lifting it clicks: the host does both (browser.b's Session.touch), as
// this answers.

const FINGERS = new Map();	// the host's number for it -> what is known of it
let nextpointer = 2;	// (1 is the mouse)
let ASTOUCH = null;	// the finger whose click is being made of the mouse's: no pointer events but its own
const TOUCHSLOP = 15;	// how far a finger may stray, in px, before it is no tap
const fingerof = (pointer) => { for (const f of FINGERS.values()) if (f.pointer === pointer) return f; return null; };

const fingerplace = (f, buttons) => { const [, , sx, sy] = N.viewport(); return pointinit(f.x + sx, f.y + sy, buttons); };	// (it is kept where it is in the view)
function fingerinit(f, type) {
	const down = type === 'pointerdown', over = /over|enter|out|leave/.test(type);
	const up = type === 'pointerup' || !f.moving && (type === 'pointerout' || type === 'pointerleave') || type === 'pointercancel' || type === 'lostpointercapture';
	return {...fingerplace(f, up ? 0 : 1), detail: 0, pointerId: f.pointer, pointerType: 'touch', isPrimary: f.primary, width: 1, height: 1, pressure: up ? 0 : 1,
		button: down || type === 'pointerup' || over && !f.moving ? 0 : -1, cancelable: !/cancel|capture/.test(type)};
}
function fingerfire(f, i, type, extra) {
	return !i || dispatch(wrap(i), trusted(new PointerEvent(type, {...fingerinit(f, type), ...extra})));
}
// whose it is now, told before its next event (4.1.3.1)
function fingercapture(f) {
	if (f.wants && !f.wants.isConnected)
		f.wants = null;
	if (f.has && f.has !== f.wants) {
		const t = f.has.isConnected ? f.has : document;
		f.has = null;
		dispatch(t, trusted(new PointerEvent('lostpointercapture', fingerinit(f, 'lostpointercapture'))));
	}
	if (f.wants && f.wants !== f.has) {
		f.has = f.wants;
		fingerfire(f, idof(f.has), 'gotpointercapture');
	}
}
// n goes from the page: it holds no finger any more, wherever it is put
function fingerless(n) {
	for (const f of FINGERS.values())
		if (f.wants && (idof(f.wants) === n || seeninside(n, idof(f.wants))))
			f.wants = null;
}
// it is over element i now; 0, over nothing
function fingerover(f, i) {
	const was = f.over && indocument(f.over) ? f.over : 0;
	if (i === was)
		return;
	f.over = i;
	const from = overchain(was), to = overchain(i), still = {bubbles: false, cancelable: false, composed: false};
	const rel = (n) => n ? {relatedTarget: wrap(n)} : {};
	if (was) {
		fingerfire(f, was, 'pointerout', rel(i));
		for (const e of from)
			!to.includes(e) && fingerfire(f, e, 'pointerleave', {...still, ...rel(i)});
	}
	if (i) {
		fingerfire(f, i, 'pointerover', rel(was));
		for (const e of to.reverse())
			!from.includes(e) && fingerfire(f, e, 'pointerenter', {...still, ...rel(was)});
	}
}
function touchfire(f, type, cancelable) {
	const t = f.target;
	const all = [...FINGERS.values()].filter((g) => !g.up).map((g) => g.touch);
	const init = fingerplace(f, 0);
	return dispatch(t, trusted(new TouchEvent(type, {bubbles: true, cancelable, composed: true, view: G, detail: 0,
		shiftKey: init.shiftKey, ctrlKey: init.ctrlKey, altKey: init.altKey, metaKey: init.metaKey,
		touches: all, targetTouches: all.filter((x) => x.target === t), changedTouches: [f.touch]})));
}
function touchat(f) {
	const init = fingerplace(f, 0);
	f.touch = new Touch({identifier: f.id, target: f.target, clientX: init.clientX, clientY: init.clientY, screenX: init.screenX, screenY: init.screenY,
		pageX: init.pageX, pageY: init.pageY, radiusX: 0.5, radiusY: 0.5, force: 1});
}

// Which ways a finger that came down on i may scroll (11.1): touch-action
// of it and of what it is in, as far as what the scroll is of.  1 across, 2 down.
function touchways(i, dx, dy) {
	const ways = {left: true, right: true, up: true, down: true};
	for (; i && N.kind(i) === ELEMENT; i = fingerup(i)) {
		const d = N.computed(i, 'display');
		if (N.ns(i) === 0 && (d === 'inline' && !REPLACEDS.has(N.name(i)) || /^table-(row|column)/.test(d)))
			continue;	// (it is not theirs)
		const a = N.computed(i, 'touch-action');
		if (a && a !== 'auto' && a !== 'manipulation') {
			const l = a.split(' ');
			for (const [k, also] of [['left', 'pan-x'], ['right', 'pan-x'], ['up', 'pan-y'], ['down', 'pan-y']])
				if (!l.includes('pan-' + k) && !l.includes(also))
					ways[k] = false;
		}
		if (N.name(i) === 'input' && N.ns(i) === 0 && lowtype(i) === 'range') {	// (along it, it is the slider's)
			const [a, b] = /^(vertical|sideways)/.test(N.computed(i, 'writing-mode')) || N.computed(i, 'appearance') === 'slider-vertical' ? ['up', 'down'] : ['left', 'right'];
			ways[a] = ways[b] = false;
		}
		const [, , cw, ch, sw, sh] = N.elscroll(i, 0, 0, false) || [];
		if (cw > 0 && (sw > cw && Math.abs(dx) >= Math.abs(dy) && /auto|scroll/.test(N.computed(i, 'overflow-x')) || sh > ch && Math.abs(dy) > Math.abs(dx) && /auto|scroll/.test(N.computed(i, 'overflow-y'))))
			break;
	}
	return (dx > 0 && ways.left || dx < 0 && ways.right ? 1 : 0) | (dy > 0 && ways.up || dy < 0 && ways.down ? 2 : 0);
}
const REPLACEDS = new Set(['img', 'video', 'canvas', 'iframe', 'object', 'embed', 'input', 'textarea', 'select', 'button', 'svg', 'audio']);
const fingerup = (i) => { const p = N.parent(i); return p ? N.kind(p) === ELEMENT ? p : W[p] instanceof ShadowRoot ? idof(W[p]._host) : 0 : 0; };

// A finger: how, its number and where.  What the host is to do: 0
// nothing; moved, 4 to scroll across by it, 8 down, 12 both; lifted, 1 to
// click where it was, and then to say 'clicked'.
function finger(node, x, y, how, id) {
	let f = FINGERS.get(id);
	if (how === 'clicked') {
		ASTOUCH = null;
		return 0;
	}
	const [, , sx, sy] = N.viewport();
	[x, y] = [x - sx, y - sy];
	if (how === 'start') {
		const i = element(node) || rootel();
		if (!i)
			return 0;
		let n = 0;
		while ([...FINGERS.values()].some((g) => g.id === n))
			n++;
		f = {id: n, pointer: nextpointer++, primary: ![...FINGERS.values()].some((g) => g.primary), target: wrap(i), over: 0, x, y, x0: x, y0: y,
			wants: null, has: null, alone: FINGERS.size === 0, tap: true, taken: false, bare: false, scrolls: false, gone: false, up: false};
		for (const g of FINGERS.values())
			g.tap = false;
		FINGERS.set(id, f);
		POINTERS.add(f.pointer);
		// (as touch-action is now, whatever its events change: 11.1)
		f.may = [touchways(i, 1, 0) & 1, touchways(i, -1, 0) & 1, touchways(i, 0, 1) & 2, touchways(i, 0, -1) & 2];
		fingerover(f, i);
		f.wants = f.target;
		activated = N.now();
		if (Math.abs(x - clickplace[0]) >= 5 || Math.abs(y - clickplace[1]) >= 5)
			clickedat = 0;	// (down elsewhere, whatever comes of it: the next click is no second one)
		if (!fingerfire(f, indocument(i) ? i : 0, 'pointerdown'))
			f.bare = true;
		fingercapture(f);
		touchat(f);
		if (!touchfire(f, 'touchstart', true))
			f.taken = true;
		return 0;
	}
	if (!f)
		return 0;
	const [dx, dy] = [x - f.x, y - f.y];
	[f.x, f.y] = [x, y];
	if (how === 'move') {
		if (!dx && !dy)
			return 0;
		if (Math.abs(x - f.x0) > TOUCHSLOP || Math.abs(y - f.y0) > TOUCHSLOP)
			f.tap = false;
		const first = !f.moved;
		f.moved = true;
		if (!f.gone) {
			fingercapture(f);
			const at = f.has ? idof(f.has) : element(node);
			f.moving = true;	// (what it leaves and enters now is by no button)
			fingerover(f, at);
			f.moving = false;
			rawheard && at && indocument(at) && fingerfire(f, at, 'pointerrawupdate');
			at && indocument(at) && fingerfire(f, at, 'pointermove');
		}
		touchat(f);
		const go = touchfire(f, 'touchmove', !f.scrolls);
		if (!go && !f.scrolls && first)
			f.taken = true;	// (it is the page's until it is lifted)
		if (f.taken || !go && !f.scrolls || FINGERS.size > 1 && !f.scrolls)
			return 0;
		if (!f.scrolls) {
			if (f.tap && !(Math.abs(x - f.x0) > 3 || Math.abs(y - f.y0) > 3))
				return 0;
			const ways = f.may[x > f.x0 ? 0 : 1] | f.may[y > f.y0 ? 2 : 3];
			const main = Math.abs(x - f.x0) > Math.abs(y - f.y0) ? 1 : 2;
			if (!(ways & main)) {
				f.taken = true;
				return 0;
			}
			f.scrolls = true;
			f.tap = false;
			f.ways = ways;
			fingergone(f);
			return ways << 2;
		}
		return (f.ways | (dx ? f.may[dx > 0 ? 0 : 1] : 0) | (dy ? f.may[dy > 0 ? 2 : 3] : 0)) << 2;
	}
	// lifted, or taken away
	if (!f.gone) {
		if (how === 'end') {
			fingercapture(f);
			const at = f.has ? idof(f.has) : element(node) || idof(f.target);
			fingerover(f, at);
			at && indocument(at) && fingerfire(f, at, 'pointerup');
			f.at = f.has && f.has !== f.target ? at : 0;	// (what has taken it is what is clicked)
			f.wants = null;
			fingercapture(f);
			fingerover(f, 0);
		} else
			fingergone(f);
	}
	FINGERS.delete(id);
	POINTERS.delete(f.pointer);
	touchat(f);
	const go = touchfire(f, how === 'end' ? 'touchend' : 'touchcancel', how === 'end' && !f.scrolls);
	if (how !== 'end' || !go || f.taken || !f.tap || !f.alone)
		return 0;
	activated = N.now();
	ASTOUCH = {pointer: f.pointer, bare: f.bare, at: f.at || 0};	// (until the host says the click is done)
	return 1;
}
// its pointer has no more to say: what it does is scroll, or nobody's
function fingergone(f) {
	f.gone = true;
	fingercapture(f);
	const at = f.has ? idof(f.has) : f.over;
	at && indocument(at) && fingerfire(f, at, 'pointercancel');
	f.wants = null;
	fingercapture(f);
	fingerover(f, 0);
}
