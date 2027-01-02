
// ---- observers of layout: Resize Observer 1, Intersection Observer ----

// They are asked once a frame (dom.js's frame), and a frame comes when the
// document has changed, been scrolled or been resized while one observes
// (watching).

const INTERSECTIONS = [];	// {observer, el, was, vis}: was, the last threshold told of; -1, none yet
const RESIZES = [];		// {observer, el, box, w, h}: the size last told of
const watching = () => INTERSECTIONS.length > 0 || RESIZES.length > 0;
let watchgen = -1, watchview = '';
let watchimgs = 0;	// a timer: an image on its way will change the sizes of what is there, and no script need hear of it

function scheduleobserve() {
	if (watching()) {
		watchgen = -1;
		atframe();
	}
}
function observe() {
	if (!watching())
		return;
	let view = N.viewport().join(' ');
	for (const [i, r] of FRAMEDOCS)
		if (r.doc && !r.gone)
			view += ' ' + N.viewport(i).join(' ');
	if (watchgen === N.gen() && watchview === view)
		return;
	const more = RESIZES.length > 0 && resized();
	[watchgen, watchview] = [more ? -1 : N.gen(), view];
	if (more)	// (the next frame's, whichever comes first: a timer for it could miss that)
		atframe();
	intersected();
	if (!watchimgs && !N.image(0)[0])
		watchimgs = settimer(() => { watchimgs = 0; scheduleobserve(); }, 100, [], false);
}

const frozen = (l) => Object.freeze(l);
const optionsof = (what, o) => {
	if (o !== undefined && o !== null && typeof o !== 'object' && typeof o !== 'function')
		throw new TypeError("Failed to " + what + ": The provided value is not of type '" + (what.includes('Resize') ? 'ResizeObserverOptions' : 'IntersectionObserverInit') + "'.");
	return o || {};
};

class ResizeObserverSize {
	constructor() {
		const [key, w, h] = arguments;
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_w: w, _h: h});
	}
	get inlineSize() { return this._w; }
	get blockSize() { return this._h; }
}
class ResizeObserverEntry {
	constructor() {
		const [key, el] = arguments;
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		const s = sizesof(el), turned = s.turned;
		const size = (w, h) => frozen([turned ? new ResizeObserverSize(KEY, h, w) : new ResizeObserverSize(KEY, w, h)]);
		const d = G.devicePixelRatio * s.zoom;
		hidden(this, {_t: el, _r: new DOMRectReadOnly(s.x, s.y, s.cw, s.ch), _b: size(s.bw, s.bh), _c: size(s.cw, s.ch),
			_d: size(Math.round(s.cw * d), Math.round(s.ch * d))});
	}
	get target() { return this._t; }
	get contentRect() { return this._r; }
	get borderBoxSize() { return this._b; }
	get contentBoxSize() { return this._c; }
	get devicePixelContentBoxSize() { return this._d; }
}
// an svg not in another's drawing, but as what a foreignObject holds, is laid out by CSS
const hasbox = (el) => el instanceof SVGSVGElement && (!el.ownerSVGElement || el.parentNode instanceof SVGForeignObjectElement);
// el's border and content boxes, the content's corner in the padding box
function sizesof(el) {
	const i = idof(el), none = {bw: 0, bh: 0, cw: 0, ch: 0, x: 0, y: 0, turned: false, zoom: 1};
	if (!connected(i))
		return none;
	if (el instanceof SVGElement && !hasbox(el)) {
		const b = el instanceof SVGGraphicsElement ? N.bbox(i) : [], zoom = +N.computed(i, '\0zoom') || 1;
		return b.length === 4 ? {...none, zoom, bw: b[2], bh: b[3], cw: b[2], ch: b[3]} : none;
	}
	const s = N.computed(i, '\0sizes');
	if (!s)
		return none;
	const [bw, bh, cw, ch, x, y, turned, zoom] = s.split(' ').map(Number);
	// (their fractions, which the boxes are drawn without)
	const c = computedstyle(i), part = (v, b, all) => { v = parseFloat(v) - (c.boxSizing === 'border-box' ? all - b : 0); return Math.abs(v - b) < 1 ? v - b : 0; };
	const fw = part(c.width, cw, bw), fh = part(c.height, ch, bh);
	return {bw: (bw + fw) / zoom, bh: (bh + fh) / zoom, cw: (cw + fw) / zoom, ch: (ch + fh) / zoom, x: x / zoom, y: y / zoom, turned: turned === 1, zoom};
}
const depthof = (el) => { let n = 0; for (let e = el; e; e = e.parentNode || e.host) n++; return n; };
function resized() {
	let deep = 0;
	for (let turn = 0; turn < 1000; turn++) {
		const by = new Map();
		let skipped = false, least = Infinity;
		for (const e of RESIZES) {
			if (cvskips(idof(e.el)))
				continue;
			const s = sizesof(e.el), k = e.box === 'device-pixel-content-box' ? G.devicePixelRatio * s.zoom : 1;
			let [w, h] = e.box === 'border-box' ? [s.bw, s.bh] : [s.cw, s.ch];
			if (k !== 1 || e.box === 'device-pixel-content-box')
				[w, h] = [Math.round(w * k), Math.round(h * k)];
			if (s.turned)
				[w, h] = [h, w];
			if (w === e.w && h === e.h)
				continue;
			const d = depthof(e.el);
			if (d <= deep) {
				skipped = true;
				continue;
			}
			least = Math.min(least, d);
			if (!by.has(e.observer))
				by.set(e.observer, []);
			by.get(e.observer).push([e, w, h]);
		}
		if (!by.size) {
			if (skipped) {
				const message = 'ResizeObserver loop completed with undelivered notifications.';
				dispatch(G, trusted(new ErrorEvent('error', {cancelable: true, message, filename: pageurl})));
			}
			return skipped;	// (some are to be told in the next frame)
		}
		const tell = [];
		for (const o of [...RESIZERS])
			if (by.has(o))
				tell.push([o, by.get(o).map(([e, w, h]) => { [e.w, e.h] = [w, h]; return new ResizeObserverEntry(KEY, e.el); })]);
		for (const [o, l] of tell) {
			try { o._callback.call(o, l, o); } catch (x) { report(x); }
			N.drain();
		}
		deep = least;
	}
	return false;
}
const RESIZERS = new Set();	// in the order they were made

class ResizeObserver {
	constructor(callback) {
		if (typeof callback !== 'function')
			throw new TypeError("Failed to construct 'ResizeObserver': parameter 1 is not of type 'Function'.");
		hidden(this, {_callback: callback});
	}
	observe(target, options = {}) {
		if (!(target instanceof Element))
			throw new TypeError("Failed to execute 'observe' on 'ResizeObserver': parameter 1 is not of type 'Element'.");
		const o = optionsof("execute 'observe' on 'ResizeObserver'", options), box = o.box === undefined ? 'content-box' : str(o.box);
		if (!['border-box', 'content-box', 'device-pixel-content-box'].includes(box))
			throw new TypeError("Failed to execute 'observe' on 'ResizeObserver': Failed to read the 'box' property from 'ResizeObserverOptions': The provided value '" + box + "' is not a valid enum value of type ResizeObserverBoxOptions.");
		const k = RESIZES.findIndex((e) => e.observer === this && e.el === target);
		if (k >= 0) {
			if (RESIZES[k].box === box)
				return;
			RESIZES.splice(k, 1);
		}
		if (!RESIZERS.has(this))
			RESIZERS.add(this);
		RESIZES.push({observer: this, el: target, box, w: -1, h: -1});
		scheduleobserve();
	}
	unobserve(target) {
		if (!(target instanceof Element))
			throw new TypeError("Failed to execute 'unobserve' on 'ResizeObserver': parameter 1 is not of type 'Element'.");
		const k = RESIZES.findIndex((e) => e.observer === this && e.el === target);
		if (k >= 0)
			RESIZES.splice(k, 1);
	}
	disconnect() {
		if (!(this instanceof ResizeObserver))
			throw new TypeError('Illegal invocation');
		for (let k = RESIZES.length - 1; k >= 0; k--)
			if (RESIZES[k].observer === this)
				RESIZES.splice(k, 1);
		RESIZERS.delete(this);
	}
}

// rootMargin, scrollMargin: one to four of pixels or percent; [what is
// written, the four as [pixels, percent]]
function marginsof(what, v) {
	const bad = (m) => domerr('SyntaxError', "Failed to construct 'IntersectionObserver': " + m);
	const l = str(v).trim().split(/\s+/).filter((x) => x);
	if (l.length > 4)
		throw bad('Extra text found at the end of ' + what + '.');
	const m = l.map((x) => {
		const g = /^([+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?)(px|cm|mm|q|in|pt|pc|%)$/i.exec(x);
		if (!g)
			throw bad(what + ' must be specified in pixels or percent.');
		return g[2] === '%' ? [0, +g[1]] : [Math.trunc(+g[1] * {px: 1, cm: 96 / 2.54, mm: 96 / 25.4, q: 96 / 101.6, in: 96, pt: 4 / 3, pc: 16}[g[2].toLowerCase()]) + 0, 0];
	});
	if (!m.length)
		m.push([0, 0]);
	m[1] = m[1] || m[0];
	m[2] = m[2] || m[0];
	m[3] = m[3] || m[1];
	return [m.map(([p, c]) => c ? c + '%' : p + 'px').join(' '), m];
}
class IntersectionObserver {
	constructor(callback, options = {}) {
		if (typeof callback !== 'function')
			throw new TypeError("Failed to construct 'IntersectionObserver': parameter 1 is not of type 'Function'.");
		const o = optionsof("construct 'IntersectionObserver'", options), root = o.root === undefined ? null : o.root;
		if (root !== null && !(root instanceof Element) && !(root instanceof Document))
			throw new TypeError("Failed to construct 'IntersectionObserver': Failed to read the 'root' property from 'IntersectionObserverInit': The provided value is not of type '(Document or Element)'.");
		const margin = marginsof('rootMargin', o.rootMargin === undefined ? '0px' : o.rootMargin), scroll = marginsof('scrollMargin', o.scrollMargin === undefined ? '0px' : o.scrollMargin);
		let t = o.threshold === undefined ? 0 : o.threshold;
		t = (t !== null && typeof t === 'object' && t[Symbol.iterator] ? [...t] : [t]).map((x) => {
			x = +x;
			if (!isFinite(x))
				throw new TypeError("Failed to construct 'IntersectionObserver': Failed to read the 'threshold' property from 'IntersectionObserverInit': The provided double value is non-finite.");
			return Math.fround(x);
		});
		if (t.some((x) => x < 0 || x > 1))
			throw new RangeError("Failed to construct 'IntersectionObserver': Threshold values must be numbers between 0 and 1");
		const delay = Math.trunc(+o.delay || 0), track = !!o.trackVisibility;
		if (track && delay < 100)
			throw domerr('NotSupportedError', "Failed to construct 'IntersectionObserver': To enable the 'trackVisibility' option, you must also use a 'delay' option with a value of at least 100. Visibility is more expensive to compute than the basic intersection; enabling this option may negatively affect your page's performance. Please make sure you *really* need visibility tracking before enabling the 'trackVisibility' option.");
		if (!t.length)
			t.push(0);
		hidden(this, {_callback: callback, _root: root, _margin: margin, _scroll: scroll, _t: frozen(t.sort((a, b) => a - b)), _delay: delay,
			_track: track, _queue: [], _posted: false, _at: -Infinity});
	}
	get root() { return this._root; }
	get rootMargin() { return this._margin[0]; }
	get scrollMargin() { return this._scroll[0]; }
	get thresholds() { return this._t; }
	get delay() { return this._delay; }
	get trackVisibility() { return this._track; }
	observe(target) {
		if (!(target instanceof Element))
			throw new TypeError("Failed to execute 'observe' on 'IntersectionObserver': parameter 1 is not of type 'Element'.");
		if (!INTERSECTIONS.some((e) => e.observer === this && e.el === target))
			INTERSECTIONS.push({observer: this, el: target, was: -1, vis: false});
		scheduleobserve();
	}
	unobserve(target) {
		if (!(target instanceof Element))
			throw new TypeError("Failed to execute 'unobserve' on 'IntersectionObserver': parameter 1 is not of type 'Element'.");
		const k = INTERSECTIONS.findIndex((e) => e.observer === this && e.el === target);
		if (k >= 0)
			INTERSECTIONS.splice(k, 1);
	}
	disconnect() {
		if (!(this instanceof IntersectionObserver))
			throw new TypeError('Illegal invocation');
		for (let k = INTERSECTIONS.length - 1; k >= 0; k--)
			if (INTERSECTIONS[k].observer === this)
				INTERSECTIONS.splice(k, 1);
	}
	takeRecords() { return this._queue.splice(0); }
}
class IntersectionObserverEntry {
	constructor(init) {
		if (init === null || typeof init !== 'object')
			throw new TypeError("Failed to construct 'IntersectionObserverEntry': 1 argument required, but only 0 present.");
		for (const k of ['boundingClientRect', 'intersectionRatio', 'intersectionRect', 'isIntersecting', 'isVisible', 'rootBounds', 'target', 'time'])
			if (init[k] === undefined)
				throw new TypeError("Failed to construct 'IntersectionObserverEntry': Failed to read the '" + k + "' property from 'IntersectionObserverEntryInit': Required member is undefined.");
		const rect = (r) => new DOMRectReadOnly(r.x, r.y, r.width, r.height);
		hidden(this, {_time: +init.time, _root: init.rootBounds === null ? null : rect(init.rootBounds), _rect: rect(init.boundingClientRect), _inter: rect(init.intersectionRect),
			_is: !!init.isIntersecting, _vis: !!init.isVisible, _ratio: +init.intersectionRatio, _target: init.target});
	}
	get time() { return this._time; }
	get rootBounds() { return this._root; }
	get boundingClientRect() { return this._rect; }
	get intersectionRect() { return this._inter; }
	get isIntersecting() { return this._is; }
	get isVisible() { return this._vis; }
	get intersectionRatio() { return this._ratio; }
	get target() { return this._target; }
}
// {touch, rect, inter, root}: how el meets o's root, each [x, y, w, h] in the window
function meeting(o, el) {
	const r = o._root, home = r ? r instanceof Document ? r : docof(idof(r)) : document;	// (whose viewport, or whose element, the root is)
	const [vw, vh] = N.viewport(home === document ? 0 : idof(home)), i = idof(el), m = o._margin[1];
	const grown = ([x, y, w, h]) => {
		const [t, e, b, l] = m.map(([p, c], k) => p + c * (k & 1 ? w : h) / 100);
		return [x - l, y - t, w + l + e, Math.abs(h + t + b) < 1e-6 ? 0 : h + t + b];
	};
	const element = r instanceof Element, port = o._scroll[1].map(([p, c], k) => p + c * (k & 1 ? vw : vh) / 100), view = grown([0 - port[3], 0 - port[0], vw + port[1] + port[3], vh + port[0] + port[2]]);
	const none = {touch: false, rect: [0, 0, 0, 0], inter: [0, 0, 0, 0], root: [0, 0, 0, 0]};
	if (!indocument(i) || r && !indocument(idof(r)) || home !== document && !home._frame || element && docof(i) !== home)
		return none;
	let at = i, given = '';
	if (el instanceof SVGElement && !hasbox(el)) {	// (in its drawing: a rectangle of the svg's)
		const v = el.farthestViewportElement || el.ownerSVGElement;
		if (!v || !indocument(idof(v)))
			return none;
		const a = el.getBoundingClientRect(), b = v.getBoundingClientRect();
		at = idof(v);
		given = ' ' + [a.x - b.x, a.y - b.y, a.width, a.height].join(' ');
	}
	const s = N.computed(at, '\0inter ' + [element ? idof(r) : 0, ...m.flat(), ...o._scroll[1].flat()].join(' ') + given);
	if (!s)
		return none;
	const [flags, ...n] = s.split(' ').map(Number), rect = n.slice(0, 4);
	let c = n.slice(4, 8), touch = flags & 1;
	// out of the frames it is in, each showing so much of what is in it
	let dx = 0, dy = 0;
	for (let d = docof(i); touch && d !== home; ) {
		const f = d._frame;
		if (!f)
			return none;
		const [w, h] = N.viewport(idof(d)), e = wrap(f.el), b = e.getBoundingClientRect();
		const [t0, r0, b0, l0] = o._scroll[1].map(([p, q], k) => p + q * (k & 1 ? w : h) / 100);	// (it scrolls: the scroll margin is its too)
		const x = Math.max(c[0], -l0), y = Math.max(c[1], -t0), x1 = Math.min(c[0] + c[2], w + r0), y1 = Math.min(c[1] + c[3], h + b0);
		const px = e.clientLeft + (parseFloat(N.computed(f.el, 'padding-left')) || 0), py = e.clientTop + (parseFloat(N.computed(f.el, 'padding-top')) || 0);
		dx += b.x + px;
		dy += b.y + py;
		if (x1 < x || y1 < y) {
			touch = 0;
			break;
		}
		const t = N.computed(f.el, '\0inter ' + [0, ...m.flat(), ...o._scroll[1].flat()].join(' ') + ' ' + [x + px, y + py, x1 - x, y1 - y].join(' ')).split(' ').map(Number);
		c = t.slice(5, 9);
		touch = t[0] & 1;
		d = docof(f.el);
	}
	if (!element) {
		const x = Math.max(c[0], view[0]), y = Math.max(c[1], view[1]), x1 = Math.min(c[0] + c[2], view[0] + view[2]), y1 = Math.min(c[1] + c[3], view[1] + view[3]);
		c = [x, y, x1 - x, y1 - y];
		touch = touch && x1 >= x && y1 >= y;
	} else if (!(flags & 2))
		touch = 0;
	if (touch)	// (told in its own window's place)
		c = [c[0] - dx, c[1] - dy, c[2], c[3]];
	return {touch: !!touch, rect, inter: touch ? c : [0, 0, 0, 0], root: element ? n.slice(8, 12) : view};
}
function intersected() {
	const time = N.now();
	let later = Infinity;
	for (const e of INTERSECTIONS) {
		const o = e.observer;
		if (e.was === -1 && !indocument(idof(e.el)))
			continue;
		if (o._delay > 0 && time !== o._at) {
			if (time - o._at < o._delay) {
				later = Math.min(later, o._delay - (time - o._at));
				continue;
			}
			o._at = time;
		}
		const {touch, rect, inter, root} = meeting(o, e.el), area = rect[2] * rect[3];
		const ratio = !touch ? 0 : area > 0 ? Math.min(1, inter[2] * inter[3] / area) : 1;
		let k = 0;
		while (touch && k < o._t.length && o._t[k] <= ratio)
			k++;
		const vis = o._track && k > 0 && uncovered(e.el, inter);
		if (k === e.was && vis === e.vis)
			continue;
		e.was = k;
		e.vis = vis;
		o._queue.push(new IntersectionObserverEntry({time, rootBounds: new DOMRectReadOnly(...root), boundingClientRect: new DOMRectReadOnly(...rect),
			intersectionRect: new DOMRectReadOnly(...inter), isIntersecting: k > 0, isVisible: vis, intersectionRatio: ratio, target: e.el}));
		if (!o._posted) {
			o._posted = true;
			settimer(() => {
				o._posted = false;
				const l = o.takeRecords();
				if (l.length)
					try { o._callback.call(o, l, o); } catch (x) { report(x); }
			}, 0, [], false);
		}
	}
	if (later < Infinity)
		settimer(scheduleobserve, later, [], false);
}
// whether el is surely seen as it is: nothing over it, and no effect or
// transform but a move or a larger scale on it or round it
function uncovered(el, [x, y, w, h]) {
	for (let p = el; p instanceof Element; p = p.parentNode || p.host) {
		const c = computedstyle(idof(p));
		if (c.opacity !== '1' || c.filter !== 'none' || c.mixBlendMode !== 'normal' || p === el && c.visibility !== 'visible')
			return false;
		if (c.transform !== 'none') {
			const m = new DOMMatrix(c.transform);
			if (!m.is2D || m.b || m.c || m.a !== m.d || m.a < 1)
				return false;
		}
	}
	for (const [a, b] of [[.5, .5], [0, 0], [1, 0], [0, 1], [1, 1]]) {
		const t = document.elementsFromPoint(Math.min(Math.max(x + a * w, x + .5), x + w - .5), Math.min(Math.max(y + b * h, y + .5), y + h - .5))
			.find((e) => { for (let p = e; p instanceof Element; p = p.parentNode) if (computedstyle(idof(p)).opacity === '0') return false; return true; });
		if (!t || t !== el && !el.contains(t))
			return false;
	}
	return true;
}

// what a thing of theirs says is asked of one that is one
for (const C of [ResizeObserver, ResizeObserverEntry, ResizeObserverSize, IntersectionObserver, IntersectionObserverEntry])
	for (const k of Object.getOwnPropertyNames(C.prototype)) {
		const d = Object.getOwnPropertyDescriptor(C.prototype, k), own = (x) => x instanceof C && Object.getOwnPropertyNames(x).some((n) => n[0] === '_');
		if (k === 'constructor' || !d.get)
			continue;
		const get = {['get ' + k]() { if (!own(this)) throw new TypeError('Illegal invocation'); return d.get.call(this); }}['get ' + k];
		defineProperty(C.prototype, k, {get, set: undefined, enumerable: d.enumerable, configurable: true});
	}
