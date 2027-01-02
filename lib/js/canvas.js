// The 2D context (HTML §4.12.5.1), a part of dom.js: jsdom.b puts this
// where that says canvas.js.
//
// A bitmap is the browser's (module/web/canvas.m), known here by a
// number.  The calls a script makes are kept as SVG until the task ends
// or something reads the bitmap, then drawn over what it has.  Paths are
// kept as they fall on the bitmap, whatever the transform was when each
// point was added.  Whether a bitmap has pixels from elsewhere, and so
// may be read, is the browser's to say (canvas.m's taint), not this
// file's.

const SURFACES = new FinalizationRegistry((id) => N.canvas('free', [id]));
const UNDRAWN = new Set();	// surfaces with calls not drawn yet

class Surface {
	constructor(w, h, opaque) {
		this.w = w > 0 ? Math.floor(w) : 0;
		this.h = h > 0 ? Math.floor(h) : 0;
		this.opaque = opaque;
		this.wide = 2;		// Display P3's colours: 0 never, 1 always, 2 if what is drawn on it has them
		this.id = 0;		// the bitmap's, once it has one
		this.node = 0;		// the canvas element that shows it
		this.place = null;	// or the OffscreenCanvas of one another realm has (worker.js)
		this.ops = [];
		this.defs = [];
		this.n = 0;		// ids given in defs
		this.pics = new Set();	// the bitmaps ops draw from
		this.from = new Set();	// the surfaces those are
		this.users = new Set();	// surfaces with ops that draw from this one
		this.due = false;
		this.gen = 0;
	}
	open() {
		if (this.id === 0 && this.w > 0 && this.h > 0) {
			const r = N.canvas('new', [this.w, this.h, this.opaque ? 1 : 0, this.wide]);
			if (r[0]) {
				this.id = r[0];
				SURFACES.register(this, this.id, this);
			}
		}
		return this.id;
	}
	drop() {	// the bitmap, and what was to be drawn on it
		for (const u of this.users)
			u.flush();
		this.forget();
		if (this.id) {
			SURFACES.unregister(this);
			N.canvas('free', [this.id]);
			this.id = 0;
		}
	}
	tainted() {	// whether it has pixels scripts may not read
		this.flush();
		return this.id !== 0 && N.canvas('tainted', [this.id])[0] === 1;
	}
	take() {	// the bitmap, given away
		this.flush();
		const id = this.open();
		if (id)
			SURFACES.unregister(this);
		this.id = 0;
		return id;
	}
	give(id) {
		this.drop();
		this.id = id;
		if (id)
			SURFACES.register(this, id, this);
	}
	forget() {
		this.ops = [];
		this.defs = [];
		this.pics.clear();
		for (const s of this.from)
			s.users.delete(this);
		this.from.clear();
		UNDRAWN.delete(this);
	}
	add(op) {
		this.ops.push(op);
		UNDRAWN.add(this);
		if (this.ops.length > 1000)
			this.flush();
		this.later();
	}
	use(s) {	// a surface or bitmap drawn from as it is now
		if (s instanceof Surface) {
			if (s !== this) {
				s.flush();
				s.users.add(this);
				this.from.add(s);
			} else
				this.flush();
			this.pics.add(s.open());
			return s.id;
		}
		this.pics.add(s);
		return s;
	}
	flush() {
		if (this.ops.length === 0)
			return;
		for (const u of this.users)	// (what they draw is this as it was)
			u.flush();
		const s = `<svg xmlns="http://www.w3.org/2000/svg" width="${this.w}" height="${this.h}">${this.defs.length ? '<defs>' + this.defs.join('') + '</defs>' : ''}${this.ops.join('')}</svg>`;
		const pics = [...this.pics];
		this.forget();
		if (this.open())
			N.canvas('draw', [this.id, ...pics], s);
	}
	later() {
		if (this.due)
			return;
		this.due = true;
		Promise.resolve().then(() => {
			this.due = false;
			this.flush();
			this.show();
		});
	}
	show() {
		if (this.place)
			sendframe(this.place, this);
		if (this.node) {
			N.setattr(this.node, '\u0000bitmap', this.open() + ' ' + ++this.gen);
			N.canvas('show', [this.id]);
		}
	}
	def(f) {	// f(id) is an element to go by that id
		const id = 'd' + this.n++;
		this.defs.push(f(id));
		return id;
	}
}

// ---- matrices: [a, b, c, d, e, f] ----

const CID = [1, 0, 0, 1, 0, 0];
const cmul = (m, n) => [m[0] * n[0] + m[2] * n[1], m[1] * n[0] + m[3] * n[1], m[0] * n[2] + m[2] * n[3], m[1] * n[2] + m[3] * n[3],
	m[0] * n[4] + m[2] * n[5] + m[4], m[1] * n[4] + m[3] * n[5] + m[5]];
function cinv(m) {
	const d = m[0] * m[3] - m[1] * m[2];
	if (!d || !isFinite(d))
		return null;
	return [m[3] / d, -m[1] / d, -m[2] / d, m[0] / d, (m[2] * m[5] - m[3] * m[4]) / d, (m[1] * m[4] - m[0] * m[5]) / d];
}
const cisid = (m) => m[0] === 1 && m[1] === 0 && m[2] === 0 && m[3] === 1 && m[4] === 0 && m[5] === 0;
const cmat = (m, name = 'transform') => cisid(m) ? '' : ` ${name}="matrix(${m.join(' ')})"`;
function matrixof(a) {	// a DOMMatrix2DInit, or six numbers
	if (a.length < 2)
		return a[0] === undefined ? CID : flat2d(a[0]);
	return a.slice(0, 6).map(Number);
}
const finite = (...a) => a.every((x) => isFinite(x));
function arity(f, a, n) {
	if (a.length < n)
		throw new TypeError(`Failed to execute '${f}': ${n} arguments required, but only ${a.length} present.`);
}

// ---- paths: segments [op, x, y, ...] as they fall on the bitmap ----

// a long that must be in range (WebIDL's EnforceRange)
function clong(v, f) {
	v = Math.trunc(+v);
	if (!(v >= -2147483648 && v <= 2147483647))
		throw new TypeError(`Failed to execute '${f}': Value is ${Number.isFinite(v) ? "outside the 'long' value range" : 'non-finite'}.`);
	return v + 0;
}

const ALINE = {cap: 'round', dash: [], dashoff: 0};
class CPath {
	constructor() { this.s = []; this.x = 0; this.y = 0; this.sx = 0; this.sy = 0; }
	copy() { const p = new CPath(); p.s = this.s.slice(); [p.x, p.y, p.sx, p.sy] = [this.x, this.y, this.sx, this.sy]; return p; }
	move(x, y) { this.s.push(['M', x, y]); this.x = this.sx = x; this.y = this.sy = y; }
	line(x, y) { if (!this.s.length) this.move(x, y); this.s.push(['L', x, y]); this.x = x; this.y = y; }
	quad(a, b, x, y) { if (!this.s.length) this.move(a, b); this.s.push(['Q', a, b, x, y]); this.x = x; this.y = y; }
	cubic(a, b, c, d, x, y) { if (!this.s.length) this.move(a, b); this.s.push(['C', a, b, c, d, x, y]); this.x = x; this.y = y; }
	close() {
		if (this.s.length && this.s[this.s.length - 1][0] !== 'Z') {
			this.s.push(['Z']);
			this.x = this.sx;
			this.y = this.sy;
		}
	}
	d(m) {	// as an SVG path, under m
		let r = '', open = false, zx = 0, zy = 0;
		for (const g of this.s) {
			if (g[0] === 'M') {
				zx = g[1];
				zy = g[2];
			} else if (open && g[0] !== 'Z')
				r += this.pt('M', [0, zx, zy], m);	// (what follows a close begins where it did)
			open = g[0] === 'Z';
			r += open ? 'Z' : this.pt(g[0], g, m);
		}
		return r;
	}
	pt(op, g, m) {
		let r = op;
		for (let k = 1; k < g.length; k += 2) {
			const x = g[k], y = g[k + 1];
			r += m ? `${m[0] * x + m[2] * y + m[4]} ${m[1] * x + m[3] * y + m[5]} ` : x + ' ' + y + ' ';
		}
		return r;
	}
	pruned() {	// without its lines of no length, and the subpaths they were all of (HTML 4.12.5.1.8, "trace a path")
		const q = new CPath();
		let x = 0, y = 0, at = -1;	// (at: where a subpath with nothing in it yet begins)
		for (const g of this.s) {
			if (g[0] === 'M') {
				if (at >= 0)
					q.s.length = at;
				at = q.s.length;
			} else if (g[0] === 'Z') {
				if (at >= 0) {
					q.s.length = at;
					q.s.push(['M', x, y]);
					continue;
				}
			} else {
				let still = true;
				for (let k = 1; k < g.length; k += 2)
					still = still && g[k] === x && g[k + 1] === y;
				if (still)
					continue;
				at = -1;
			}
			q.s.push(g);
			if (g[0] !== 'Z')
				[x, y] = g.slice(-2);
		}
		if (at >= 0)
			q.s.length = at;
		return q;
	}
	addpath(p, m) {
		for (const g of p.s) {
			const q = [g[0]];
			for (let k = 1; k < g.length; k += 2)
				q.push(m[0] * g[k] + m[2] * g[k + 1] + m[4], m[1] * g[k] + m[3] * g[k + 1] + m[5]);
			this.s.push(q);
			if (g[0] === 'M')
				[this.sx, this.sy] = [q[1], q[2]];
			if (g[0] !== 'Z')
				[this.x, this.y] = q.slice(-2);
			else
				[this.x, this.y] = [this.sx, this.sy];
		}
	}
	lines() {	// its subpaths as points
		const r = [];
		let c = null, x = 0, y = 0;
		for (const g of this.s) {
			if (g[0] === 'M') {
				r.push(c = [[g[1], g[2]]]);
				c.closed = false;
			} else if (g[0] === 'Z') {
				if (c) {
					c.closed = true;
					const at = c[0];
					r.push(c = [at]);
					c.closed = false;
					[x, y] = at;
				}
				continue;
			} else if (g[0] === 'L')
				c.push([g[1], g[2]]);
			else
				for (let k = 1; k <= 16; k++) {
					const t = k / 16, u = 1 - t;
					if (g[0] === 'Q')
						c.push([u * u * x + 2 * u * t * g[1] + t * t * g[3], u * u * y + 2 * u * t * g[2] + t * t * g[4]]);
					else
						c.push([u * u * u * x + 3 * u * u * t * g[1] + 3 * u * t * t * g[3] + t * t * t * g[5],
							u * u * u * y + 3 * u * u * t * g[2] + 3 * u * t * t * g[4] + t * t * t * g[6]]);
				}
			x = g[g.length - 2];
			y = g[g.length - 1];
		}
		return r;
	}
	has(x, y, rule) {
		let wind = 0, edge = false;
		for (const c of this.lines())
			for (let k = 0; k < c.length; k++) {
				const [ax, ay, bx, by] = [...c[k], ...c[(k + 1) % c.length]].map((v) => Math.max(-1e150, Math.min(1e150, v)));	// (scaled past any number)
				const side = (bx - ax) * (y - ay) - (x - ax) * (by - ay);
				if (side === 0 && x >= Math.min(ax, bx) && x <= Math.max(ax, bx) && y >= Math.min(ay, by) && y <= Math.max(ay, by))
					edge = true;
				if (ay <= y ? by > y && side > 0 : by <= y && side < 0)
					wind += ay <= y ? 1 : -1;
			}
		return edge || (rule === 'evenodd' ? (wind & 1) === 1 : wind !== 0);
	}
	near(x, y, w, d = ALINE) {	// whether x, y is within w of its line, dashed and ended as d says
		const sum = d.dash.reduce((a, b) => a + b, 0), ends = [];	// where a dash or the line stops, and which way
		let hit = false;
		for (const c of this.lines()) {
			const n = c.length + (c.closed ? 1 : 0) - 1;
			let at = 0;
			for (let k = 0; k < n; k++) {
				const [ax, ay] = c[k], [bx, by] = c[(k + 1) % c.length], dx = bx - ax, dy = by - ay, l = Math.hypot(dx, dy);
				const along = l ? ((x - ax) * dx + (y - ay) * dy) / l : 0;
				// the parts of it drawn, each from and to how far along, and whether the line ends there
				const parts = [];
				if (!sum)
					parts.push([0, l, k === 0 && !c.closed, k === n - 1 && !c.closed]);
				else {
					let p = (at + d.dashoff) % sum, j = 0;
					if (p < 0)
						p += sum;
					while (p >= d.dash[j] && j < d.dash.length - 1)
						p -= d.dash[j++];
					for (let s = -p, tries = 0; s < l && tries < 1e5; tries++) {
						const e = s + d.dash[j];
						if (!(j & 1) && e >= 0)
							parts.push([Math.max(s, 0), Math.min(e, l), s >= 0, e <= l]);
						s = e;
						j = (j + 1) % d.dash.length;
					}
				}
				for (let [s, e, s0, e0] of parts) {
					const ux = l ? dx / l : 0, uy = l ? dy / l : 0;
					if (d.cap === 'square') {
						s0 && (s -= w);
						e0 && (e += w);
					}
					if (d.cap !== 'round' && (s0 && along < s || e0 && along > e))
						continue;
					const t = Math.max(s, Math.min(e, along));
					if (d.cap !== 'round') {
						s0 && ends.push([ax + s * ux, ay + s * uy, -ux, -uy]);
						e0 && ends.push([ax + e * ux, ay + e * uy, ux, uy]);
					}
					if (l ? Math.hypot(ax + t * ux - x, ay + t * uy - y) <= w : Math.hypot(ax - x, ay - y) <= w && d.cap !== 'butt') {
						if (t === along || d.cap === 'round')
							return true;
						hit = true;	// (at a corner: unless it is past an end there)
					}
				}
				at += l;
			}
		}
		return hit && !ends.some(([ex, ey, ux, uy]) => Math.hypot(x - ex, y - ey) <= w && (x - ex) * ux + (y - ey) * uy > 0);
	}
}

// what a context and a Path2D both do (CanvasPath): _p is the path, _tm()
// the transform points go through
const PATHCALLS = {
	moveTo(x, y) { arity('moveTo', arguments, 2); x = +x; y = +y; if (!finite(x, y)) return; const m = this._tm(); this._p.move(m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]); },
	lineTo(x, y) { arity('lineTo', arguments, 2); x = +x; y = +y; if (!finite(x, y)) return; const m = this._tm(); this._p.line(m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]); },
	closePath() { this._p.close(); },
	quadraticCurveTo(a, b, x, y) {
		arity('quadraticCurveTo', arguments, 4);
		[a, b, x, y] = [+a, +b, +x, +y];
		if (!finite(a, b, x, y))
			return;
		const m = this._tm();
		this._p.quad(m[0] * a + m[2] * b + m[4], m[1] * a + m[3] * b + m[5], m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]);
	},
	bezierCurveTo(a, b, c, d, x, y) {
		arity('bezierCurveTo', arguments, 6);
		[a, b, c, d, x, y] = [+a, +b, +c, +d, +x, +y];
		if (!finite(a, b, c, d, x, y))
			return;
		const m = this._tm();
		this._p.cubic(m[0] * a + m[2] * b + m[4], m[1] * a + m[3] * b + m[5], m[0] * c + m[2] * d + m[4], m[1] * c + m[3] * d + m[5],
			m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]);
	},
	rect(x, y, w, h) {
		arity('rect', arguments, 4);
		[x, y, w, h] = [+x, +y, +w, +h];
		if (!finite(x, y, w, h))
			return;
		rectpath(this._p, this._tm(), x, y, w, h);
	},
	arc(x, y, r, a0, a1, ccw = false) {
		arity('arc', arguments, 5);
		[x, y, r, a0, a1] = [+x, +y, +r, +a0, +a1];
		if (!finite(x, y, r, a0, a1))
			return;
		if (r < 0)
			throw domerr('IndexSizeError', 'The radius provided (' + r + ') is negative.');
		arcpath(this._p, this._tm(), x, y, r, r, 0, a0, a1, !!ccw);
	},
	ellipse(x, y, rx, ry, rot, a0, a1, ccw = false) {
		arity('ellipse', arguments, 7);
		[x, y, rx, ry, rot, a0, a1] = [+x, +y, +rx, +ry, +rot, +a0, +a1];
		if (!finite(x, y, rx, ry, rot, a0, a1))
			return;
		if (rx < 0 || ry < 0)
			throw domerr('IndexSizeError', 'The radius provided is negative.');
		arcpath(this._p, this._tm(), x, y, rx, ry, rot, a0, a1, !!ccw);
	},
	arcTo(x1, y1, x2, y2, r) {
		arity('arcTo', arguments, 5);
		[x1, y1, x2, y2, r] = [+x1, +y1, +x2, +y2, +r];
		if (!finite(x1, y1, x2, y2, r))
			return;
		if (r < 0)
			throw domerr('IndexSizeError', 'The radius provided (' + r + ') is negative.');
		const p = this._p, m = this._tm();
		if (!p.s.length)
			PATHCALLS.moveTo.call(this, x1, y1);
		const i = cinv(m);
		if (!i)
			return;
		const x0 = i[0] * p.x + i[2] * p.y + i[4], y0 = i[1] * p.x + i[3] * p.y + i[5];
		const [ax, ay, bx, by] = [x0 - x1, y0 - y1, x2 - x1, y2 - y1], la = Math.hypot(ax, ay), lb = Math.hypot(bx, by);
		const cr = ax * by - ay * bx;
		if (la < 1e-9 || lb < 1e-9 || r === 0 || Math.abs(cr) < 1e-9 * la * lb)
			return PATHCALLS.lineTo.call(this, x1, y1);
		const th = Math.acos(Math.max(-1, Math.min(1, (ax * bx + ay * by) / (la * lb)))), t = r / Math.tan(th / 2), h = r / Math.sin(th / 2);
		const mx = ax / la + bx / lb, my = ay / la + by / lb, ml = Math.hypot(mx, my), cx = x1 + mx / ml * h, cy = y1 + my / ml * h;
		const s0 = Math.atan2(y1 + ay / la * t - cy, x1 + ax / la * t - cx), s1 = Math.atan2(y1 + by / lb * t - cy, x1 + bx / lb * t - cx);
		arcpath(p, m, cx, cy, r, r, 0, s0, s1, cr > 0);
	},
	roundRect(x, y, w, h, radii = 0) {
		arity('roundRect', arguments, 4);
		[x, y, w, h] = [+x, +y, +w, +h];
		if (typeof radii !== 'object' || radii === null || !(Symbol.iterator in radii))
			radii = [radii];
		const l = [...radii].map((r) => typeof r === 'object' && r !== null ? [r.x === undefined ? 0 : +r.x, r.y === undefined ? 0 : +r.y] : [+r, +r]);
		if (l.length < 1 || l.length > 4)
			throw new RangeError(`Failed to execute 'roundRect': ${l.length} radii provided. Between one and four radii are necessary.`);
		if (!finite(x, y, w, h) || !finite(...l.flat()))
			return;
		if (l.some((r) => r[0] < 0 || r[1] < 0))
			throw new RangeError("Failed to execute 'roundRect': Radius value is negative.");
		let c = [l[0], l[1] || l[0], l[2] || l[0], l[3] || l[1] || l[0]].map((r) => r.slice());	// from the top left, clockwise
		let cw = true;
		if (w < 0) {
			cw = !cw;
			x += w;
			w = -w;
			c = [c[1], c[0], c[3], c[2]];
		}
		if (h < 0) {
			cw = !cw;
			y += h;
			h = -h;
			c = [c[3], c[2], c[1], c[0]];
		}
		const fits = (l, r) => r > l ? l / r : 1;
		const k = Math.min(fits(w, c[0][0] + c[1][0]), fits(h, c[1][1] + c[2][1]), fits(w, c[2][0] + c[3][0]), fits(h, c[3][1] + c[0][1]));
		for (const r of c) {
			r[0] *= k;
			r[1] *= k;
		}
		const P = Math.PI, p = this._p, m = this._tm(), at = (px, py) => p.move(m[0] * px + m[2] * py + m[4], m[1] * px + m[3] * py + m[5]);
		const corner = (cx, cy, r, a) => arcpath(p, m, cx, cy, r[0], r[1], 0, cw ? a : a + P / 2, cw ? a + P / 2 : a, !cw);
		at(x + c[0][0], y);
		const four = [() => corner(x + w - c[1][0], y + c[1][1], c[1], -P / 2), () => corner(x + w - c[2][0], y + h - c[2][1], c[2], 0),
			() => corner(x + c[3][0], y + h - c[3][1], c[3], P / 2), () => corner(x + c[0][0], y + c[0][1], c[0], P)];
		if (!cw)
			four.reverse();
		for (const f of four)
			f();
		p.close();
		at(x, y);
	},
};
function rectpath(p, m, x, y, w, h) {
	const pt = (a, b) => [m[0] * a + m[2] * b + m[4], m[1] * a + m[3] * b + m[5]];
	p.move(...pt(x, y));
	p.line(...pt(x + w, y));
	p.line(...pt(x + w, y + h));
	p.line(...pt(x, y + h));
	p.close();
}
function arcpath(p, m, x, y, rx, ry, rot, a0, a1, ccw) {
	const T = 2 * Math.PI;
	let sweep = ccw ? a0 - a1 : a1 - a0;
	if (sweep >= T)
		sweep = T;
	else if (sweep < 0)
		sweep = T - -sweep % T;	// (once round, for a whole number of turns back)
	if (ccw)
		sweep = -sweep;
	const c = Math.cos(rot), s = Math.sin(rot), u = cmul(m, [c * rx, s * rx, -s * ry, c * ry, x, y]);	// the unit circle's
	const pt = (a, b) => [u[0] * a + u[2] * b + u[4], u[1] * a + u[3] * b + u[5]];
	const from = pt(Math.cos(a0), Math.sin(a0));
	if (p.s.length)
		p.line(...from);
	else
		p.move(...from);
	const n = Math.ceil(Math.abs(sweep) / (Math.PI / 4) - 1e-9), da = sweep / (n || 1), k = 4 / 3 * Math.tan(da / 4);
	for (let i = 0; i < n; i++) {
		const t0 = a0 + i * da, t1 = i === n - 1 && Math.abs(sweep) === T ? a0 : t0 + da;
		const c0 = Math.cos(t0), s0 = Math.sin(t0), c1 = Math.cos(t1), s1 = Math.sin(t1);
		p.cubic(...pt(c0 - k * s0, s0 + k * c0), ...pt(c1 + k * s1, s1 - k * c1), ...pt(c1, s1));
	}
}

// SVG path data (SVG 2 §9.3), what there is before an error
function svgpath(p, s) {
	const re = /\s*,?\s*([-+]?(?:\d*\.\d+|\d+(?!\d|\.(?!\d)))(?:[eE][-+]?\d+)?)/y, flag = /\s*,?\s*([01])/y, cmd = /[\s,]*([MmLlHhVvCcSsQqTtAaZz])/y;
	let at = 0, x = 0, y = 0, op = '', cx = 0, cy = 0, was = '';
	const num = (r = re) => { r.lastIndex = at; const m = r.exec(s); if (!m) return NaN; at = r.lastIndex; return +m[1]; };
	const N1 = {M: 2, L: 2, H: 1, V: 1, C: 6, S: 4, Q: 4, T: 2, A: 7, Z: 0};
	for (;;) {
		cmd.lastIndex = at;
		const m = cmd.exec(s);
		if (m) {
			op = m[1];
			at = cmd.lastIndex;
		} else if (!op || op === 'Z' || op === 'z' || at >= s.length)
			return;
		else if (op === 'M')
			op = 'L';
		else if (op === 'm')
			op = 'l';
		const O = op.toUpperCase(), a = [];
		if (!p.s.length && O !== 'M')
			return;
		for (let k = 0; k < N1[O]; k++)
			a.push(num(O === 'A' && (k === 3 || k === 4) ? flag : re));
		if (a.some((v) => isNaN(v)))
			return;
		if (op !== O && O !== 'A')
			for (let k = 0; k < a.length; k++)
				a[k] += O === 'V' ? y : O === 'H' ? x : k & 1 ? y : x;
		if (op === 'a') {
			a[5] += x;
			a[6] += y;
		}
		switch (O) {
		case 'M': p.move(a[0], a[1]); break;
		case 'L': p.line(a[0], a[1]); break;
		case 'H': p.line(a[0], y); break;
		case 'V': p.line(x, a[0]); break;
		case 'C': p.cubic(...a); [cx, cy] = [a[2], a[3]]; break;
		case 'S': {
			const [x1, y1] = was === 'C' || was === 'S' ? [2 * x - cx, 2 * y - cy] : [x, y];
			p.cubic(x1, y1, ...a);
			[cx, cy] = [a[0], a[1]];
			break;
		}
		case 'Q': p.quad(...a); [cx, cy] = [a[0], a[1]]; break;
		case 'T':
			[cx, cy] = was === 'Q' || was === 'T' ? [2 * x - cx, 2 * y - cy] : [x, y];
			p.quad(cx, cy, ...a);
			break;
		case 'A': svgarc(p, x, y, a); break;
		case 'Z': p.close(); break;
		}
		[x, y, was] = [p.x, p.y, O];
	}
}
function svgarc(p, x0, y0, [rx, ry, rot, large, sweep, x, y]) {
	if (x0 === x && y0 === y)
		return;
	rx = Math.abs(rx);
	ry = Math.abs(ry);
	if (!rx || !ry)
		return p.line(x, y);
	rot *= Math.PI / 180;
	const c = Math.cos(rot), s = Math.sin(rot), dx = (x0 - x) / 2, dy = (y0 - y) / 2, px = c * dx + s * dy, py = c * dy - s * dx;
	const l = Math.sqrt(px * px / (rx * rx) + py * py / (ry * ry));
	if (l > 1) {
		rx *= l;
		ry *= l;
	}
	const q = rx * rx * py * py + ry * ry * px * px;
	const k = (large === sweep ? -1 : 1) * Math.sqrt(Math.max(0, (rx * rx * ry * ry - q) / q)), ux = k * rx * py / ry, uy = -k * ry * px / rx;
	const a0 = Math.atan2((py - uy) / ry, (px - ux) / rx), a1 = Math.atan2((-py - uy) / ry, (-px - ux) / rx);
	const n = p.s.length;
	arcpath(p, CID, c * ux - s * uy + (x0 + x) / 2, s * ux + c * uy + (y0 + y) / 2, rx, ry, rot, a0, a1, !sweep);
	p.s.splice(n, 1);	// (the line to where it begins, which is where it is)
	p.x = x;
	p.y = y;
}

class Path2D {
	constructor(p) {
		hidden(this, {_p: new CPath()});
		if (p instanceof Path2D)
			this._p = p._p.copy();
		else if (p !== undefined)
			svgpath(this._p, str(p));
	}
	addPath(p, m) {
		if (!(p instanceof Path2D))
			throw new TypeError("Failed to execute 'addPath' on 'Path2D': parameter 1 is not of type 'Path2D'.");
		const t = matrixof(m === undefined ? [] : [m]);
		if (finite(...t))
			this._p.addpath(p._p === this._p ? p._p.copy() : p._p, t);
	}
}
hidden(Path2D.prototype, PATHCALLS);
hidden(Path2D.prototype, {_tm() { return CID; }});

// ---- colours, gradients and patterns ----

const CCOLOURS = new Map();
// a colour as [r, g, b, a], each to 255; null when it is none
function ccolour(node, s) {
	let c = CCOLOURS.get(s);
	if (c !== undefined)
		return c;
	// (random() is by an element, Values 5 9; so are font-relative lengths, and a canvas of no document has none)
	const r = /random(-item)?\(/i.test(s) || node === 0 && /[\d.](?:r?em|r?ex|r?ch|r?ic|r?lh|r?cap)\b/i.test(s) ? [] : N.canvas('colour', [node], s);
	c = null;
	if (r.length === 2) {
		c = r[0];
		c.text = r[1] || '';	// (as it is said, when it is not of a kind an old one can say)
	}
	if (!/currentcolor/i.test(s)) {
		if (CCOLOURS.size > 2000)
			CCOLOURS.clear();
		CCOLOURS.set(s, c);
	}
	return c;
}
const chex = (c) => '#' + c.map((v) => (v < 16 ? '0' : '') + v.toString(16)).join('');
function ccss(c) {
	if (c.text)
		return c.text;
	if (c[3] === 255)
		return chex(c.slice(0, 3));
	let a = Math.round(c[3] / 2.55) / 100;
	if (Math.round(a * 255) !== c[3])
		a = Math.round(c[3] / 0.255) / 1000;
	return `rgba(${c[0]}, ${c[1]}, ${c[2]}, ${a})`;
}

// a gradient with a colour in it of no old kind goes between them in
// Oklab (CSS Color 4 12.1): with stops enough to look it
const lin = (v) => (v /= 255) <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
const unlin = (v) => 255 * (v <= 0.0031308 ? v * 12.92 : 1.055 * v ** (1 / 2.4) - 0.055);
function oklab([r, g, b]) {
	[r, g, b] = [lin(r), lin(g), lin(b)];
	const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b), m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b),
		s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
	return [0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s, 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s, 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s];
}
function unoklab([L, a, b]) {
	const l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3, m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3, s = (L - 0.0894841775 * a - 1.291485548 * b) ** 3;
	return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s, -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s, -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s]
		.map((v) => Math.max(0, Math.min(255, Math.round(unlin(Math.max(0, v))))));
}
function cstops(l) {
	if (!l.some(([, c]) => c.text))
		return l;
	const r = [];
	l.forEach(([o, c], k) => {
		r.push([o, c]);
		if (k + 1 === l.length || l[k + 1][0] === o)
			return;
		const [o1, c1] = l[k + 1], p = oklab(c), q = oklab(c1), a = c[3], b = c1[3];
		for (let i = 1; i < 16; i++) {
			const t = i / 16, al = a + (b - a) * t;
			r.push([o + (o1 - o) * t, [...(al ? unoklab(p.map((v, j) => (v * a * (1 - t) + q[j] * b * t) / al)) : [0, 0, 0]), al]]);
		}
	});
	return r;
}

class CanvasGradient {
	constructor(key, k, a) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_k: k, _a: a, _s: []});
	}
	addColorStop(o, c) {
		arity('addColorStop', arguments, 2);
		o = +o;
		if (!isFinite(o))
			throw new TypeError("Failed to execute 'addColorStop' on 'CanvasGradient': The provided double value is non-finite.");
		if (o < 0 || o > 1)
			throw domerr('IndexSizeError', `The provided value (${o}) is outside the range (0.0, 1.0).`);
		const v = ccolour(0, str(c));
		if (!v)
			throw domerr('SyntaxError', `The value provided ('${str(c)}') could not be parsed as a color.`);
		this._s.push([o, v]);
	}
	// as a paint on s whose user space is m of the bitmap's
	_paint(s, m) {
		const a = this._a;
		if (!this._s.length || this._k === 'linear' && a[0] === a[2] && a[1] === a[3] || this._k === 'radial' && a[0] === a[3] && a[1] === a[4] && a[2] === a[5])
			return 'none';
		const stops = cstops(this._s.map((v, k) => [v, k]).sort((p, q) => p[0][0] - q[0][0] || p[1] - q[1]).map(([v]) => v))
			.map(([o, c]) => `<stop offset="${o}" stop-color="${chex(c.slice(0, 3))}" stop-opacity="${c[3] / 255}"/>`).join('');
		const t = ' gradientUnits="userSpaceOnUse"' + cmat(m, 'gradientTransform');
		return `url(#${s.def((id) => this._k === 'linear' ? `<linearGradient id="${id}"${t} x1="${a[0]}" y1="${a[1]}" x2="${a[2]}" y2="${a[3]}">${stops}</linearGradient>`
			: this._k === 'radial' ? `<radialGradient id="${id}"${t} fx="${a[0]}" fy="${a[1]}" fr="${a[2]}" cx="${a[3]}" cy="${a[4]}" r="${a[5]}">${stops}</radialGradient>`
			: `<conicGradient id="${id}"${t} fr="${a[0]}" cx="${a[1]}" cy="${a[2]}">${stops}</conicGradient>`)})`;
	}
}
class CanvasPattern {
	constructor(key, s, w, h, rep) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_s: s, _w: w, _h: h, _rep: rep, _m: CID});
	}
	setTransform(m) {
		const t = matrixof(m === undefined ? [] : [m]);
		if (finite(...t))
			this._m = t;
	}
	_paint(s, m, smooth) {
		if (!this._w || !this._h)
			return 'none';
		const b = s.use(this._s);
		return `url(#${s.def((id) => `<pattern id="${id}" patternUnits="userSpaceOnUse" width="${this._w}" height="${this._h}"${cmat(cmul(m, this._m), 'patternTransform')}>`
			+ `<image width="${this._w}" height="${this._h}" preserveAspectRatio="none" href="b${b}"${smooth ? ' data-smooth="1"' : ''}/></pattern>`)})`;
	}
	// the part of the bitmap it paints, m its user space: a clip, '' all of it
	_strip(s, m) {
		if (this._rep === 'repeat')
			return '';
		const t = cmul(m, this._m), i = cinv(t);
		if (!i)
			return 'nM0 0';
		const X = [], Y = [];
		for (const [x, y] of [[-1, -1], [s.w + 1, -1], [s.w + 1, s.h + 1], [-1, s.h + 1]]) {
			X.push(i[0] * x + i[2] * y + i[4]);
			Y.push(i[1] * x + i[3] * y + i[5]);
		}
		let [x0, y0, x1, y1] = [Math.min(...X), Math.min(...Y), Math.max(...X), Math.max(...Y)];
		if (this._rep !== 'repeat-x')
			[x0, x1] = [0, this._w];
		if (this._rep !== 'repeat-y')
			[y0, y1] = [0, this._h];
		if (this._rep === 'repeat-x')
			[y0, y1] = [0, this._h];
		if (this._rep === 'repeat-y')
			[x0, x1] = [0, this._w];
		const p = new CPath();
		rectpath(p, t, x0, y0, x1 - x0, y1 - y0);
		return 'n' + p.d();
	}
}

// ---- pictures ----

class ImageBitmap {
	constructor(key, s, el) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_s: s, _el: el || null});	// el: the image it is all of, whose stored pixels image-orientation: none asks for
	}
	get width() { return this._s ? this._s.w : 0; }
	get height() { return this._s ? this._s.h : 0; }
	close() { if (this._s) this._s.drop(); this._s = null; }
}

// ---- elements (HTML in canvas, WICG) ----
//
// A drawable element in a canvas is laid out and painted by the browser
// when a script draws it.  Its picture may show what a script may not
// know, so it taints what it is drawn on.

// an element as it looked when it was captured.  _m: its width and
// height in CSS pixels, how many of the bitmap's pixels one is, the
// bitmap's corner in those, and its canvas's content box's size
class ElementImage {
	constructor(key, s, m, of) {	// (of: the canvas and the element it is of)
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_s: s, _m: m, _of: of});
	}
	close() { if (this._s) this._s.drop(); this._s = null; }
}

// Where a drawable element is taken to be, for what asks and what is
// clicked: at its canvas's corner, moved by the transform it was last
// drawn with or given (updateElementGeometry), {c: its canvas, m, clip,
// n: how late it was put there, the topmost last}
const GEOMS = new Map();
let geomlast = 0, drawgen = -1, drawsome = false;
// the drawable element i is or is in, of a canvas that draws them; 0 for none
function drawnunder(i) {
	const g = N.gen();
	if (g !== drawgen) {
		drawgen = g;
		drawsome = N.descendants(1, 'name', 'canvas').some((c) => N.attr(c, 'content') === 'drawable') || SHADOWS.length > 0 && SHADOWS.some((s) => N.descendants(idof(s), 'name', 'canvas').some((c) => N.attr(c, 'content') === 'drawable'));
	}
	if (!drawsome)
		return 0;
	let d = 0;
	for (let p = i; p; p = flatup(p)) {
		if (!d && N.kind(p) === ELEMENT && N.attr(p, 'drawable') !== null)
			d = p;
		else if (p !== i && N.name(p) === 'canvas' && N.ns(p) === 0)
			return N.attr(p, 'content') === 'drawable' ? d : 0;
	}
	return 0;
}
function canvasround(d) {
	do
		d = flatup(d);
	while (d && !(N.name(d) === 'canvas' && N.ns(d) === 0));
	return d;
}
// where canvas c shows its bitmap w by h, on the page
function canvasplace(c, w, h) {
	const [, x, y, bw, bh] = seenbox(c), px = (side) => ((parseFloat(N.computed(c, 'border-' + side + '-width')) || 0) + (parseFloat(N.computed(c, 'padding-' + side)) || 0)) * (+N.computed(c, '\0zoom') || 1);
	const [l, t, r, b] = [px('left'), px('top'), px('right'), px('bottom')];
	return [x + l + (bw - l - r - w) / 2, y + t + (bh - t - b - h) / 2];
}
const IDENTITY = [1, 0, 0, 1, 0, 0];
const flat = (m) => m ? [m.m11, m.m12, m.m21, m.m22, m.m41, m.m42] : IDENTITY;
// what N.box gives of i, in drawable d, as it is shown
function geobox(i, d, b) {
	const c = canvasround(d), at = b[0] ? N.canvas('elementat', [c, d]) : [];
	if (at.length < 7)
		return b;
	const [ax, ay, , , z, w, h] = at, m = flat((GEOMS.get(d) || {}).m), [ox, oy] = canvasplace(c, w, h);
	const [x0, y0, x1, y1] = [(b[1] - ax) / z, (b[2] - ay) / z, (b[1] + b[3] - ax) / z, (b[2] + b[4] - ay) / z];
	const p = [[x0, y0], [x1, y0], [x0, y1], [x1, y1]].map(([x, y]) => [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]]);
	const xs = p.map((q) => q[0]), ys = p.map((q) => q[1]), [l, t] = [Math.min(...xs), Math.min(...ys)];
	return [b[0], ox + l * z, oy + t * z, (Math.max(...xs) - l) * z, (Math.max(...ys) - t) * z, ...b.slice(5)];
}
// what is drawn on canvas c at a point of the page, the topmost first
function geohits(c, x, y) {
	const r = [];
	for (const [d, g] of [...GEOMS].filter(([d, g]) => g.c === c && drawnunder(d) === d && canvasround(d) === c).sort((p, q) => q[1].n - p[1].n)) {
		const at = N.canvas('elementat', [c, d]);
		if (at.length < 7)
			continue;
		const [ax, ay, , , z, w, h] = at, m = flat(g.m), [ox, oy] = canvasplace(c, w, h), det = m[0] * m[3] - m[1] * m[2];
		const u = (x - ox) / z, v = (y - oy) / z;
		if (!det || g.clip && !(u >= g.clip.x && v >= g.clip.y && u < g.clip.x + g.clip.width && v < g.clip.y + g.clip.height))
			continue;
		const px = ((u - m[4]) * m[3] - (v - m[5]) * m[2]) / det * z + ax, py = ((v - m[5]) * m[0] - (u - m[4]) * m[1]) / det * z + ay;
		const under = (e) => {	// (what is after is over what is before, and what it holds over it)
			for (const k of N.children(e, true).reverse())
				if (N.attr(k, 'drawable') === null)
					under(k);
			const b = N.box(e);
			if (b[0] && px >= b[1] && py >= b[2] && px < b[1] + b[3] && py < b[2] + b[4] && N.computed(e, 'pointer-events') !== 'none' && N.computed(e, 'visibility') === 'visible')
				r.push(e);
		};
		under(d);
	}
	return r;
}
function geoput(d, c, m, clip, keep) {
	const g = GEOMS.get(d) || {c, m: null, clip: null, n: 0};
	g.c = c;
	if (m)
		g.m = m;
	if (clip !== undefined)
		g.clip = clip;
	if (!keep || !g.n)
		g.n = ++geomlast;
	GEOMS.set(d, g);
}
// what an offscreen canvas did to its elements' places, told of together
const GEOLATER = new Map();
class ElementGeometryUpdateEvent extends Event {
	constructor(type, init = {}) {
		super(type, init);
		hidden(this, {_elements: Object.freeze([...(init.elements || [])])});
	}
	get elements() { return this._elements; }
}
function geolater(c, d, f) {
	let l = GEOLATER.get(c);
	if (!l) {
		GEOLATER.set(c, l = []);
		queuetask(() => {
			GEOLATER.delete(c);
			const s = new Set();
			for (const [e, g] of l)
				(g(), s.add(e));
			fire(wrap(c), 'elementgeometryupdate', {elements: [...s].map(wrap)}, ElementGeometryUpdateEvent);
		});
	}
	l.push([d, f]);
}
// the canvas and the drawable that x, an element or an ElementImage, is
// for canvas o (or an offscreen one), or it throws
function geowhose(o, x, what) {
	const c = o instanceof HTMLCanvasElement ? idof(o) : o._from ? idof(o._from) : 0, bad = (why) => domerr('InvalidStateError', `Failed to execute '${what}': ${why}`);
	if (x instanceof ElementImage) {
		if (!x._s)
			throw bad('The ElementImage is closed.');
		if (x._of && x._of[0] !== c && (c || !INWORKER))
			throw bad("The ElementImage is of another canvas's element.");
		return [c, x._of ? x._of[1] : 0];
	}
	if (!(x instanceof Element))
		throw new TypeError(`Failed to execute '${what}': parameter 1 is not of type 'Element' or 'ElementImage'.`);
	if (!(o instanceof HTMLCanvasElement) || !drawablein(o, x))
		throw bad('The element is not a drawable descendant of the canvas.');
	return [c, idof(x)];
}
const geomethods = {
	getElementTransform(x) {
		const [, d] = geowhose(this, x, 'getElementTransform'), g = GEOMS.get(d);
		return g && g.m ? DOMMatrix.fromMatrix(g.m) : new DOMMatrix();
	},
	getElementImageDefaultSize(x) {
		geowhose(this, x, 'getElementImageDefaultSize');
		let m = x._m;
		if (!(x instanceof ElementImage)) {
			const at = N.canvas('elementat', [idof(this), idof(x)]);
			if (at.length < 7)
				throw domerr('InvalidStateError', "Failed to execute 'getElementImageDefaultSize': The element is not laid out.");
			m = [at[2] / at[4], at[3] / at[4], at[4], 0, 0, at[5], at[6]];
		}
		const [w, h, z, , , cw, ch] = m;
		return {width: cw > 0 ? w * this.width * z / cw : w, height: ch > 0 ? h * this.height * z / ch : h};
	},
	updateElementGeometry(x, options = {}) {
		const [c, d] = geowhose(this, x, 'updateElementGeometry'), o = options || {}, clip = o.canvasClip;
		const m = o.canvasTransform === undefined ? null : DOMMatrixReadOnly.fromMatrix(o.canvasTransform);
		const k = clip === undefined ? undefined : clip === null ? null : DOMRectReadOnly.fromRect(clip), keep = !!o.preserveHitTestOrder;
		if (!d || !c)
			return;
		if (this instanceof HTMLCanvasElement)
			geoput(d, c, m, k, keep);
		else
			geolater(c, d, () => geoput(d, c, m, k, keep));
	},
	clearElementGeometry(x) {
		const [c, d] = geowhose(this, x, 'clearElementGeometry');
		if (!d || !c)
			return;
		if (this instanceof HTMLCanvasElement)
			GEOMS.delete(d);
		else
			geolater(c, d, () => GEOMS.delete(d));
	},
};

const drawablein = (c, el) => {
	const i = c instanceof HTMLCanvasElement ? idof(c) : c._from ? idof(c._from) : 0;
	if (!i || !connected(i) || N.attr(i, 'content') !== 'drawable' || N.attr(idof(el), 'drawable') === null)
		return 0;
	for (let p = el.assignedSlot || el.parentNode; p; p = p.assignedSlot || p.parentNode || p.host)
		if (idof(p) === i)
			return i;
	return 0;
};
// el of canvas c, or what of it src covers: [surface, _m]
function celement(c, el, what, src) {
	const i = drawablein(c, el);
	if (!i)
		throw domerr('InvalidStateError', `Failed to execute '${what}': The element is not a drawable descendant of the canvas.`);
	// (the canvases in it as they are now)
	for (const k of [el, ...el.querySelectorAll('canvas')]) {
		const s = k instanceof HTMLCanvasElement ? canvasof(k) : null;
		if (s && s.ops.length) {
			s.flush();
			s.show();
		}
	}
	const r = N.canvas('element', [i, idof(el), ...src]);
	if (r.length < 10)
		return null;
	const s = new Surface(r[1], r[2], false);
	s.give(r[0]);
	return [s, r.slice(3)];
}

// canvases to be told they are painted, with the elements that changed
const PAINTS = new Map(), PAINTWATCH = new WeakMap();
class CanvasPaintEvent extends Event {
	constructor(type, init = {}) {
		super(type, init);
		hidden(this, {_changed: Object.freeze([...(init.changedElements || [])])});
	}
	get changedElements() { return this._changed; }
}
function cpaint(c, l) {
	const had = PAINTS.get(c);
	if (had)
		for (const e of l)
			had.add(e);
	else
		PAINTS.set(c, new Set(l));
	atframe();
}
function canvaspaints() {	// (in frame)
	const l = [...PAINTS];
	PAINTS.clear();
	for (const [c, ch] of l)
		if (connected(idof(c)))
			try { fire(c, 'paint', {changedElements: [...ch].filter((e) => drawablein(c, e))}, CanvasPaintEvent); } catch (x) { report(x); }
}
// one listened to is told of its elements once, and as they change
function cwatch(c) {
	if (PAINTWATCH.has(c))
		return;
	const changed = (n) => {
		const r = [];
		for (; n && n !== c; n = n.parentNode || n.host)
			if (n instanceof Element && N.attr(idof(n), 'drawable') !== null)
				r.push(n);
		return r;
	};
	const o = new MutationObserver((l) => {
		const r = new Set();
		for (const m of l)
			for (const n of [m.target, ...m.addedNodes || []])
				for (const e of changed(n))
					r.add(e);
		if (r.size)
			cpaint(c, r);
	});
	PAINTWATCH.set(c, o);
	o.observe(c, {subtree: true, childList: true, attributes: true, characterData: true});
	const all = [...c.querySelectorAll('[drawable]')];
	if (all.length)
		cpaint(c, all);
}

// images' pixels: what they are, to a bitmap; the last used last
const CPICS = new Map();
let cpixels = 0;
function cpicture(node, url, key, w, h, raw) {
	key += '|' + raw + '|' + w + '|' + h;
	let p = CPICS.get(key);
	if (p) {
		CPICS.delete(key);
		CPICS.set(key, p);
		return p;
	}
	const r = N.canvas('pic', [node, w, h, raw ? 1 : 0], url);
	if (r.length < 3)
		return null;
	p = {b: r[0], w: r[1], h: r[2], px: r[3]};
	for (const [k, q] of CPICS) {
		if (cpixels + p.px < 16 << 20)
			break;
		for (const s of UNDRAWN)
			s.flush();
		N.canvas('free', [q.b]);
		CPICS.delete(k);
		cpixels -= q.px;
	}
	cpixels += p.px;
	CPICS.set(key, p);
	return p;
}

const raworiented = (el) => isnode(el) && connected(idof(el)) && computedstyle(nodeid(el)).imageOrientation === 'none';

// what an image source has: {b: a bitmap or surface, w, h}; null when it
// has nothing to draw (yet)
function csource(im, canvas, what, sized) {
	if (im instanceof HTMLCanvasElement || im instanceof OffscreenCanvas) {
		if (!im.width || !im.height)
			throw domerr('InvalidStateError', `The image argument is a canvas element with a width or height of 0.`);
		const s = canvasof(im);
		if (!s && (im.width > 65535 || im.height > 65535 || im.width * im.height > 268435456))
			throw domerr('InvalidStateError', `The image argument is a canvas too large to be drawn.`);
		return s ? {b: s, w: s.w, h: s.h} : {b: new Surface(im.width, im.height, false), w: im.width, h: im.height};
	}
	if (im instanceof ImageBitmap) {
		if (!im._s)
			throw domerr('InvalidStateError', 'The image source is detached.');
		if (im._el && raworiented(canvas))
			return csource(im._el, canvas, what);
		return {b: im._s, w: im._s.w, h: im._s.h};
	}
	if (im instanceof CSSImageValue)
		return cpicture(0, im._u, im._u, 0, 0, false);
	if (im instanceof HTMLVideoElement)
		return null;
	if (im instanceof HTMLImageElement || im instanceof SVGElement && N.name(idof(im)) === 'image') {
		const i = idof(im);
		if (im instanceof HTMLImageElement) {
			if (!imgsource(i))
				return null;
			let st = N.image(i)[0];
			if (st === 0 && !connected(i))
				st = loosefetch(i).st;
			if (st === 2)
				throw domerr('InvalidStateError', "The HTMLImageElement provided is in the 'broken' state.");
			if (st === 0 || st === 1 && !(im.naturalWidth && im.naturalHeight))	// (none of it: an SVG of no width)
				return null;
		}
		else {
			const [st, nw, nh] = N.image(i);
			if (st === 2)
				throw domerr('InvalidStateError', "The SVGImageElement provided is in the 'broken' state.");
			if (st === 1 && !(nw && nh) && !/^\s*data:/i.test(N.attr(i, 'href') || ''))
				return null;
		}
		const [w, h] = sized || [0, 0];
		// (by how it was asked for too: a picture of another origin may be read only if that was by CORS)
		const cors = N.attr(i, 'crossorigin');
		return cpicture(i, '', (cors === null ? '' : 'cors=' + cors + ' ') + (im instanceof HTMLImageElement && N.attr(i, 'srcset') === null ? im.src : 'n' + i + ' ' + N.attr(i, 'srcset') + N.attr(i, 'href')), w, h, raworiented(im) || raworiented(canvas));
	}
	if (typeof VideoFrame !== 'undefined' && im instanceof VideoFrame)
		return null;
	throw new TypeError(`Failed to execute '${what}': The provided value is not of type '(CSSImageValue or HTMLCanvasElement or HTMLImageElement or HTMLVideoElement or ImageBitmap or OffscreenCanvas or SVGImageElement or VideoFrame)'.`);
}

// Colour spaces: a bitmap's pixels are sRGB, as the display's are, and
// one that has Display P3's colours too, a context's in that space or a
// picture's, is drawn in both (canvas(2)'s wide); they are converted as
// they are read and written.
const CSPACES = {'srgb': 0, 'display-p3': 1, 'srgb-linear': 2, 'display-p3-linear': 3};
function cspace(what, o, or) {
	if (o === undefined || o === null)
		return or;
	if (typeof o !== 'object' && typeof o !== 'function')
		throw new TypeError(`The provided value is not of type '${what}'.`);
	const v = o.colorSpace;
	if (v === undefined)
		return or;
	if (!Object.hasOwn(CSPACES, str(v)))
		throw new TypeError(`Failed to read the 'colorSpace' property from '${what}': The provided value '${str(v)}' is not a valid enum value of type PredefinedColorSpace.`);
	return str(v);
}

class ImageData {
	#data; #w; #h; #space;
	constructor(a, w, h, opts) {
		let data, wd, ht;
		if (typeof a === 'object' && a !== null) {
			arity('ImageData', arguments, 2);
			if (!(a instanceof Uint8ClampedArray))
				throw new TypeError("Failed to construct 'ImageData': parameter 1 is not of type 'Uint8ClampedArray'.");
			wd = w >>> 0;
			if (a.length === 0 || a.length % 4)
				throw domerr('InvalidStateError', 'The input data length is not a multiple of 4.');
			if (wd === 0 || a.length / 4 % wd)
				throw domerr('IndexSizeError', 'The input data length is not a multiple of (4 * width).');
			ht = a.length / 4 / wd;
			if (h !== undefined && (h >>> 0) !== ht)
				throw domerr('IndexSizeError', 'The input data length is not equal to (4 * width * height).');
			data = a;
		} else {
			arity('ImageData', arguments, 2);
			[wd, ht] = [a >>> 0, w >>> 0];
			if (!wd || !ht)
				throw domerr('IndexSizeError', 'The source width or height is zero or not a number.');
			data = new Uint8ClampedArray(4 * wd * ht);
		}
		const o = typeof a === 'object' && a !== null ? opts : h;
		const space = cspace('ImageDataSettings', o, 'srgb');
		this.#data = data;
		this.#w = wd;
		this.#h = ht;
		this.#space = space;
	}
	get width() { return this.#w; }
	get height() { return this.#h; }
	get data() { return this.#data; }
	get colorSpace() { return this.#space; }
	get pixelFormat() { this.#w; return 'rgba-unorm8'; }
}

class TextMetrics {
	#m;
	constructor(key, m) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		this.#m = m;
	}
	get width() { return this.#m.width; }
	get actualBoundingBoxLeft() { return this.#m.actualBoundingBoxLeft; }
	get actualBoundingBoxRight() { return this.#m.actualBoundingBoxRight; }
	get fontBoundingBoxAscent() { return this.#m.fontBoundingBoxAscent; }
	get fontBoundingBoxDescent() { return this.#m.fontBoundingBoxDescent; }
	get actualBoundingBoxAscent() { return this.#m.actualBoundingBoxAscent; }
	get actualBoundingBoxDescent() { return this.#m.actualBoundingBoxDescent; }
	get emHeightAscent() { return this.#m.emHeightAscent; }
	get emHeightDescent() { return this.#m.emHeightDescent; }
	get hangingBaseline() { return this.#m.hangingBaseline; }
	get alphabeticBaseline() { return this.#m.alphabeticBaseline; }
	get ideographicBaseline() { return this.#m.ideographicBaseline; }
}

// ---- the context ----

const COPS = new Set(['source-over', 'source-in', 'source-out', 'source-atop', 'destination-over', 'destination-in', 'destination-out', 'destination-atop',
	'lighter', 'copy', 'xor', 'multiply', 'screen', 'overlay', 'darken', 'lighten', 'color-dodge', 'color-burn', 'hard-light', 'soft-light',
	'difference', 'exclusion', 'hue', 'saturation', 'color', 'luminosity', 'clear']);
const cstate = () => ({
	m: CID, fill: [0, 0, 0, 255], stroke: [0, 0, 0, 255], alpha: 1, op: 'source-over', clip: '',
	lw: 1, cap: 'butt', join: 'miter', miter: 10, dash: [], dashoff: 0,
	sx: 0, sy: 0, blur: 0, scolour: [0, 0, 0, 0], filter: 'none',
	font: '10px sans-serif', align: 'start', base: 'alphabetic', dir: 'inherit', letter: '0px', word: '0px',
	kern: 'auto', stretch: 'normal', caps: 'normal', render: 'auto', lang: 'inherit', smooth: true, quality: 'low'});
let cfontel = null;
// a font property's value as the property has it; '' when it is none
// (remembered: an element's style written is a document changed, and a
// page may set its font for each word it draws)
const CFONTS = new Map();
function cfont(v) {
	let f = CFONTS.get(v);
	if (f === undefined) {
		if (CFONTS.size >= 256)
			CFONTS.clear();
		CFONTS.set(v, f = cfont1(v));
	}
	return f;
}
function cfont1(v) {
	cfontel = cfontel || htmlel('span');
	cfontel.style.font = '';
	cfontel.style.font = v;
	const s = cfontel.style.font;
	return /(^|[\s,])(inherit|initial|unset|revert|revert-layer|default)\s*(,|$)/i.test(v) || /\b(?:var|if|attr|env|inherit)\(/i.test(v) || /!\s*important/i.test(v) ? '' : s;
}

// whether a canvas's text inherits right to left
function canvasrtl(c) {
	if (connected(idof(c)))
		return computedstyle(nodeid(c)).direction === 'rtl';
	for (let e = c; e && e.nodeType === 1; e = e.parentNode)
		if (/^(ltr|rtl)$/i.test(e.getAttribute('dir') || ''))
			return e.getAttribute('dir').toLowerCase() === 'rtl';
	return false;
}
// the languages fonts have letters or ligatures of their own for, as OpenType names them
const OTLANGS = {az: 'AZE', bg: 'BGR', ca: 'CAT', crh: 'CRT', mk: 'MKD', mo: 'MOL', nl: 'NLD', pl: 'PLK', ro: 'ROM', sr: 'SRB', tr: 'TRK'};
// and the language it inherits
function canvaslang(c) {
	for (let e = c; e && e.nodeType === 1; e = e.parentNode)
		if (e.hasAttribute('lang'))
			return e.getAttribute('lang');
	return '';	// (not known: one in no document has none to take it from)
}

class Context2D {
	constructor(key, canvas, s) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_c: canvas, _s: s, _d: cstate(), _st: [], _p: new CPath(), _space: 'srgb', _hints: {desynchronized: false, willReadFrequently: false}, _tone: 'standard'});
	}
	get canvas() { return this._c; }
	_tm() { return this._d.m; }
	_node() { return this._c instanceof HTMLCanvasElement ? idof(this._c) : 0; }
	_clear() {	// as new (reset, or the canvas's size set)
		this._d = cstate();
		this._st = [];
		this._p = new CPath();
	}
	getContextAttributes() { return {alpha: !this._s.opaque, colorSpace: this._space, colorType: 'unorm8', ...this._hints, toneMapping: {mode: this._tone}}; }
	isContextLost() { return false; }
	reset() {
		const s = this._s;
		this._clear();
		s.forget();
		s.add('<g data-op="copy"/>');
	}
	save() { this._st.push({...this._d}); }
	restore() { if (this._st.length) this._d = this._st.pop(); }

	// transforms
	scale(x, y) { arity('scale', arguments, 2); if (finite(x = +x, y = +y)) this._d.m = cmul(this._d.m, [x, 0, 0, y, 0, 0]); }
	translate(x, y) { arity('translate', arguments, 2); if (finite(x = +x, y = +y)) this._d.m = cmul(this._d.m, [1, 0, 0, 1, x, y]); }
	rotate(t) { arity('rotate', arguments, 1); if (finite(t = +t)) this._d.m = cmul(this._d.m, [Math.cos(t), Math.sin(t), -Math.sin(t), Math.cos(t), 0, 0]); }
	transform(...a) { arity('transform', a, 6); a = a.slice(0, 6).map(Number); if (finite(...a)) this._d.m = cmul(this._d.m, a); }
	setTransform(...a) { if (a.length > 1) arity('setTransform', a, 6); else if (a.length && a[0] !== null && a[0] !== undefined && typeof a[0] !== 'object' && typeof a[0] !== 'function') throw new TypeError("Failed to execute 'setTransform': The provided value is not of type 'DOMMatrixInit'."); const m = matrixof(a); if (finite(...m)) this._d.m = m; }
	resetTransform() { this._d.m = CID; }
	getTransform() { return new DOMMatrix(this._d.m); }

	// styles
	get fillStyle() { const f = this._d.fill; return Array.isArray(f) ? ccss(f) : f; }
	set fillStyle(v) { this._style('fill', v); }
	get strokeStyle() { const f = this._d.stroke; return Array.isArray(f) ? ccss(f) : f; }
	set strokeStyle(v) { this._style('stroke', v); }
	_style(k, v) {
		if (v instanceof CanvasGradient || v instanceof CanvasPattern) {
			this._d[k] = v;
			if (v instanceof CanvasPattern && v._s.tainted()) {	// (HTML 4.12.5.1.21: with nothing drawn yet)
				this._s.use(v._s);
				this._s.add('<g/>');
			}
		}
		else {
			const c = ccolour(this._node(), str(v));
			if (c)
				this._d[k] = c;
		}
	}
	createLinearGradient(...a) { return this._gradient('linear', a, 4); }
	createRadialGradient(...a) {
		const g = this._gradient('radial', a, 6);
		if (g._a[2] < 0 || g._a[5] < 0)
			throw domerr('IndexSizeError', 'The radius provided is less than 0.');
		return g;
	}
	createConicGradient(...a) { return this._gradient('conic', a, 3); }
	_gradient(k, a, n) {
		arity('create' + k + 'Gradient', a, n);
		a = a.slice(0, n).map(Number);
		if (!finite(...a))
			throw new TypeError('The provided double value is non-finite.');
		return new CanvasGradient(KEY, k, a);
	}
	createPattern(im, rep) {
		arity('createPattern', arguments, 2);
		rep = rep === null ? '' : str(rep);
		if (!['', 'repeat', 'repeat-x', 'repeat-y', 'no-repeat'].includes(rep))
			throw domerr('SyntaxError', `The provided type ('${rep}') is not one of 'repeat', 'no-repeat', 'repeat-x', or 'repeat-y'.`);
		const p = csource(im, this._c, 'createPattern');
		if (!p)
			return null;
		if (!p.w || !p.h)
			return null;
		const s = new Surface(p.w, p.h, false);	// (as it is now)
		s.add(`<image width="${p.w}" height="${p.h}" preserveAspectRatio="none" href="b${s.use(p.b)}"/>`);
		s.flush();
		return new CanvasPattern(KEY, s, p.w, p.h, rep || 'repeat');
	}
	get globalAlpha() { return this._d.alpha; }
	set globalAlpha(v) { v = +v; if (v >= 0 && v <= 1) this._d.alpha = v; }
	get globalCompositeOperation() { return this._d.op; }
	set globalCompositeOperation(v) { v = str(v); if (COPS.has(v)) this._d.op = v; }
	get filter() { return this._d.filter; }
	set filter(v) {
		v = str(v);
		if (/^\s*none\s*$/i.test(v))
			this._d.filter = 'none';
		else if (!/^\s*(?:inherit|initial|unset|revert|revert-layer)?\s*$/i.test(v) && N.canvas('filter', [this._node()], 'filter:' + v)[0])
			this._d.filter = v;
	}
	get lineWidth() { return this._d.lw; }
	set lineWidth(v) { const d = this._d; v = +v; d.lw = v > 0 && isFinite(v) ? v : d.lw; }	// (d.lw: asked for of no context, it throws)
	get lineCap() { return this._d.cap; }
	set lineCap(v) { v = str(v); if (['butt', 'round', 'square'].includes(v)) this._d.cap = v; }
	get lineJoin() { return this._d.join; }
	set lineJoin(v) { v = str(v); if (['miter', 'round', 'bevel'].includes(v)) this._d.join = v; }
	get miterLimit() { return this._d.miter; }
	set miterLimit(v) { v = +v; if (v > 0 && isFinite(v)) this._d.miter = v; }
	get lineDashOffset() { return this._d.dashoff; }
	set lineDashOffset(v) { v = +v; if (isFinite(v)) this._d.dashoff = v; }
	setLineDash(l) {
		arity('setLineDash', arguments, 1);
		l = [...l].map(Number);
		if (l.every((v) => isFinite(v) && v >= 0))
			this._d.dash = l.length & 1 ? l.concat(l) : l;
	}
	getLineDash() { return this._d.dash.slice(); }
	get shadowOffsetX() { return this._d.sx; }
	set shadowOffsetX(v) { v = +v; if (isFinite(v)) this._d.sx = v; }
	get shadowOffsetY() { return this._d.sy; }
	set shadowOffsetY(v) { v = +v; if (isFinite(v)) this._d.sy = v; }
	get shadowBlur() { return this._d.blur; }
	set shadowBlur(v) { v = +v; if (isFinite(v) && v >= 0) this._d.blur = v; }
	get shadowColor() { return ccss(this._d.scolour); }
	set shadowColor(v) { const c = ccolour(this._node(), str(v)); if (c) this._d.scolour = c; }
	get imageSmoothingEnabled() { return this._d.smooth; }
	set imageSmoothingEnabled(v) { this._d.smooth = !!v; }
	get imageSmoothingQuality() { return this._d.quality; }
	set imageSmoothingQuality(v) { v = str(v); if (['low', 'medium', 'high'].includes(v)) this._d.quality = v; }

	// Elements that draw, whose user space is the bitmap's, put on it:
	// filtered, within the clip, their shadow under them, composited
	_put(inner) {
		const d = this._d, s = this._s;
		if (d.op === 'clear') {
			s.add(`<g data-op="copy"${d.clip === '' ? '' : ` data-clip="${d.clip}"`}/>`);
			return;
		}
		if (d.filter !== 'none') {
			let [t, defs] = N.canvas('filter', [this._node()], `font:${d.font};filter:${d.filter}`);
			if (t) {
				// (nor may a displacement be by a paint that may not be read: browser.b's "draw")
				if (/(?:Fill|Stroke)Paint/.test(defs) && [d.fill, d.stroke].some((v) => v instanceof CanvasPattern && v._s.tainted()))
					defs = defs.replaceAll('feDisplacementMap', 'feOffset');
				if (defs)
					s.defs.push(defs);
				inner = `<g data-bbox="0 0 ${s.w} ${s.h}" filter="${svgesc(t)}">${inner}</g>`;
			}
		}
		let a = '';
		if (d.op !== 'source-over')
			a += ` data-op="${d.op}"`;
		if (d.clip !== '')
			a += ` data-clip="${d.clip}"`;
		if (d.scolour[3] && (d.sx || d.sy || d.blur))
			a += ` data-shadow="${d.sx} ${d.sy} ${d.blur / 2} ${d.scolour[0]} ${d.scolour[1]} ${d.scolour[2]} ${d.scolour[3] / 255}"`;
		s.add(a ? `<g${a}>${inner}</g>` : inner);
	}
	// style as the attribute k of an element whose user space is u of the
	// bitmap's, and the clip a pattern has
	_paint(k, style, u) {
		if (Array.isArray(style))
			return [` ${k}="${chex(style.slice(0, 3))}"` + (style[3] === 255 ? '' : ` ${k}-opacity="${style[3] / 255}"`), ''];
		const m = u === this._d.m ? CID : cisid(u) ? this._d.m : cmul(cinv(u) || CID, this._d.m);
		return [` ${k}="${style._paint(this._s, m, this._d.smooth)}"`, style instanceof CanvasPattern ? style._strip(this._s, this._d.m) : ''];
	}
	// (an 8-bit one, as a colour's is)
	_alpha() { return this._d.alpha === 1 ? '' : ` opacity="${Math.round(this._d.alpha * 255) / 255}"`; }
	_fill(p, rule) {
		const [f, strip] = this._paint('fill', this._d.fill, CID);
		const e = `<path d="${p.d()}"${f}${rule === 'evenodd' ? ' fill-rule="evenodd"' : ''}${this._alpha()}/>`;
		this._put(strip ? `<g data-clip="${strip}">${e}</g>` : e);
	}
	_line() {
		const d = this._d;
		return ` stroke-width="${d.lw}"${d.cap === 'butt' ? '' : ` stroke-linecap="${d.cap}"`}${d.join === 'miter' ? '' : ` stroke-linejoin="${d.join}"`} stroke-miterlimit="${Math.max(1, d.miter)}"`
			+ (d.dash.some((v) => v > 0) ? ` stroke-dasharray="${d.dash.join(' ')}" stroke-dashoffset="${d.dashoff}"` : '');
	}
	_stroke(p) {
		const m = this._d.m, i = cinv(m);
		if (!i)
			return;
		p = p.pruned();
		if (!p.s.length)
			return;
		const [f, strip] = this._paint('stroke', this._d.stroke, m);
		const e = `<path d="${p.d(cisid(m) ? null : i)}" fill="none"${f}${this._line()}${cmat(m)}${this._alpha()}/>`;
		this._put(strip ? `<g data-clip="${strip}">${e}</g>` : e);
	}
	fillRect(x, y, w, h) {
		arity('fillRect', arguments, 4);
		this._d.m;
		[x, y, w, h] = [+x, +y, +w, +h];
		if (!finite(x, y, w, h) || !w || !h)
			return;
		const p = new CPath();
		rectpath(p, this._d.m, x, y, w, h);
		this._fill(p);
	}
	strokeRect(x, y, w, h) {
		arity('strokeRect', arguments, 4);
		this._d.m;
		[x, y, w, h] = [+x, +y, +w, +h];
		if (!finite(x, y, w, h) || !w && !h)
			return;
		const p = new CPath(), m = this._d.m;
		if (w && h)
			rectpath(p, m, x, y, w, h);
		else {
			p.move(m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]);
			p.line(m[0] * (x + w) + m[2] * (y + h) + m[4], m[1] * (x + w) + m[3] * (y + h) + m[5]);
			p.close();
		}
		this._stroke(p);
	}
	clearRect(x, y, w, h) {
		arity('clearRect', arguments, 4);
		this._d.m;
		[x, y, w, h] = [+x, +y, +w, +h];
		if (!finite(x, y, w, h) || !w || !h)
			return;
		const d = this._d, s = this._s;
		if (d.clip === '' && cisid(d.m) && Math.min(x, x + w) <= 0 && Math.min(y, y + h) <= 0 && Math.max(x, x + w) >= s.w && Math.max(y, y + h) >= s.h) {
			s.forget();	// (all of it: what was to be drawn need not be)
			s.add('<g data-op="copy"/>');
			return;
		}
		const p = new CPath();
		rectpath(p, d.m, x, y, w, h);
		s.add(`<g data-op="destination-out"${d.clip === '' ? '' : ` data-clip="${d.clip}"`}><path d="${p.d()}"/></g>`);
	}

	// paths
	beginPath() { this._d.m; this._p = new CPath(); }
	_given(a, f) {	// [the path, on the bitmap, what follows it] of (path?, ...)
		if (!(a[0] instanceof Path2D)) {
			if (typeof a[0] === 'object' && a[0] !== null)
				throw new TypeError(`Failed to execute '${f}': parameter 1 is not of type 'Path2D'.`);
			return [this._p, a];
		}
		const p = new CPath();
		p.addpath(a[0]._p, this._d.m);
		return [p, a.slice(1)];
	}
	_rule(r, f) {
		if (r !== undefined && r !== 'nonzero' && r !== 'evenodd')
			throw new TypeError(`Failed to execute '${f}': The provided value '${r}' is not a valid enum value of type CanvasFillRule.`);
		return r;
	}
	fill(...a) {
		const [p, [rule]] = this._given(a, 'fill');
		this._rule(rule, 'fill');
		if (p.s.length)
			this._fill(p, rule);
	}
	stroke(...a) {
		const [p] = this._given(a, 'stroke');
		if (p.s.length)
			this._stroke(p);
	}
	clip(...a) {
		const [p, [rule]] = this._given(a, 'clip');
		this._rule(rule, 'clip');
		this._d.clip += (this._d.clip === '' ? '' : '|') + (rule === 'evenodd' ? 'e' : 'n') + p.d();
	}
	isPointInPath(...a) {
		const [p, l] = this._given(a, 'isPointInPath'), [x, y, rule] = l;
		arity('isPointInPath', l, 2);
		this._rule(rule, 'isPointInPath');
		const m = this._d.m, k = Math.max(...m.slice(0, 4).map(Math.abs)) || 1;	// (it may be as large as numbers are)
		return finite(+x, +y) && !!cinv([...m.slice(0, 4).map((v) => v / k), 0, 0]) && p.has(+x, +y, rule);
	}
	isPointInStroke(...a) {
		const [p, l] = this._given(a, 'isPointInStroke'), [x, y] = l, i = cinv(this._d.m);
		arity('isPointInStroke', l, 2);
		if (!i || !finite(+x, +y))
			return false;
		const q = new CPath();
		q.addpath(p, i);
		return q.near(i[0] * x + i[2] * y + i[4], i[1] * x + i[3] * y + i[5], this._d.lw / 2, this._d);
	}
	// a ring along the path, if el has the keyboard and is in the canvas
	drawFocusIfNeeded(...a) {
		const [p, l] = a[0] instanceof Path2D ? this._given(a, 'drawFocusIfNeeded') : [this._p, a], [el] = l;
		arity('drawFocusIfNeeded', l, 1);
		if (!(el instanceof Element))
			throw new TypeError("Failed to execute 'drawFocusIfNeeded': parameter " + a.length + " is not of type 'Element'.");
		if (!p.s.length || !(this._c instanceof HTMLCanvasElement) || !this._c.contains(el) || el.ownerDocument.activeElement !== el)
			return;
		const d = this._d;
		this._d = {...cstate(), m: d.m, clip: d.clip, stroke: [16, 16, 16, 255], lw: 2, join: 'round'};
		try {
			this._stroke(p);
		} finally {
			this._d = d;
		}
	}
	scrollPathIntoView() {}

	// images
	// el or an ElementImage, x, y[, w, h], or part of it: sx, sy, sw, sh
	// (CSS pixels from its border box's corner) at x, y[, w, h]; the
	// transform that would put el where it is drawn
	drawElementImage(el, ...a) {
		const opts = a.length % 2 && isobj(a[a.length - 1]) ? a.pop() : {}, n = a.map(Number);
		if (!(el instanceof Element || el instanceof ElementImage))
			throw new TypeError("Failed to execute 'drawElementImage' on 'CanvasRenderingContext2D': parameter 1 is not of type 'Element' or 'ElementImage'.");
		if (![2, 4, 6, 8].includes(n.length))
			throw new TypeError("Failed to execute 'drawElementImage' on 'CanvasRenderingContext2D': Valid arities are: [3, 5, 7, 9], and " + (n.length + 1) + ' arguments provided.');
		if (!finite(...n))
			return new DOMMatrix();
		const src = n.length >= 6 ? n.splice(0, 4) : null;
		if (src) {
			if (src[2] < 0) { src[0] += src[2]; src[2] = -src[2]; }
			if (src[3] < 0) { src[1] += src[3]; src[3] = -src[3]; }
			if (!src[2] || !src[3])
				return new DOMMatrix();
		}
		const [gc, gd] = geowhose(this._c, el, 'drawElementImage');
		if (el instanceof Element && N.canvas('elementat', [gc, gd]).length < 7)
			throw domerr('InvalidStateError', "Failed to execute 'drawElementImage' on 'CanvasRenderingContext2D': The element is not laid out.");
		const got = el instanceof ElementImage ? [el._s, el._m] : celement(this._c, el, 'drawElementImage', src || []);
		if (!got)
			return new DOMMatrix();
		const [s, [w, h, z, bx, by, cw, ch, blend]] = got;
		const [sx, sy, sw, sh] = src || [0, 0, w, h];
		const gx = cw > 0 ? this._s.w * z / cw : 1, gy = ch > 0 ? this._s.h * z / ch : 1;	// of the canvas's pixels in a CSS one
		const [dx, dy, dw = sw * gx, dh = sh * gy] = n;
		const kx = dw / sw, ky = dh / sh;
		const m = this._d.m, b = this._s.use(s);
		if (b && dw && dh) {
			// from the bitmap's pixels to the canvas's
			const t = cmul(m, [kx / z, 0, 0, ky / z, dx + (bx / z - sx) * kx, dy + (by / z - sy) * ky]);
			let e = `<image x="0" y="0" width="${s.w}" height="${s.h}" preserveAspectRatio="none" href="b${b}"${this._d.smooth ? ' data-smooth="1"' : ''}${cmat(t)}${this._alpha()}/>`;
			const [x0, y0, x1, y1] = [sx * z - bx, sy * z - by, (sx + sw) * z - bx, (sy + sh) * z - by];
			if (x0 > 1e-4 || y0 > 1e-4 || x1 < s.w - 1e-4 || y1 < s.h - 1e-4) {
				const c = new CPath();
				rectpath(c, m, dx, dy, dw, dh);
				e = `<g data-clip="n${c.d()}">${e}</g>`;
			}
			const op = this._d.op;
			if (blend && op === 'source-over')
				this._d.op = BLENDS[blend] || op;
			this._put(e);
			this._d.op = op;
		}
		const t = new DOMMatrix(cmul(cmul([1 / gx, 0, 0, 1 / gy, 0, 0], cmul(m, [kx, 0, 0, ky, dx - sx * kx, dy - sy * ky])), IDENTITY));
		if (gc && gd && !opts.preserveElementGeometry) {
			if (this._c instanceof HTMLCanvasElement)
				geoput(gd, gc, t, null, false);
			else
				geolater(gc, gd, () => geoput(gd, gc, t, null, false));
		}
		return t;
	}
	drawImage(im, ...a) {
		const n = a.map(Number);
		if (n.length !== 2 && n.length !== 4 && n.length !== 8)
			throw new TypeError("Failed to execute 'drawImage' on 'CanvasRenderingContext2D': Valid arities are: [3, 5, 9], and " + (n.length + 1) + ' arguments provided.');
		const m = this._d.m, sized = im instanceof HTMLImageElement && n.length === 4 ? [Math.ceil(Math.abs(n[2]) * Math.hypot(m[0], m[1])) || 0, Math.ceil(Math.abs(n[3]) * Math.hypot(m[2], m[3])) || 0] : null;
		const p = csource(im, this._c, 'drawImage', sized);
		if (!p || !finite(...n))
			return;
		let [sx, sy, sw, sh, dx, dy, dw, dh] = [0, 0, p.w, p.h, n[0], n[1], p.w, p.h];
		if (n.length === 4)
			[dw, dh] = [n[2], n[3]];
		else if (n.length === 8) {
			[sx, sy, sw, sh, dx, dy, dw, dh] = n;
			if (sw < 0) { sx += sw; sw = -sw; }
			if (sh < 0) { sy += sh; sh = -sh; }
			if (dw < 0) { dx += dw; dw = -dw; }
			if (dh < 0) { dy += dh; dh = -dh; }
			// (only what is in the picture, and where that goes)
			const [x0, y0, x1, y1] = [Math.max(sx, 0), Math.max(sy, 0), Math.min(sx + sw, p.w), Math.min(sy + sh, p.h)];
			if (!sw || !sh || x1 <= x0 || y1 <= y0)
				return;
			const [kx, ky] = [dw / sw, dh / sh];
			[dx, dy, dw, dh] = [dx + (x0 - sx) * kx, dy + (y0 - sy) * ky, (x1 - x0) * kx, (y1 - y0) * ky];
			[sx, sy, sw, sh] = [x0, y0, x1 - x0, y1 - y0];
		}
		if (!dw || !dh)
			return;
		const b = this._s.use(p.b);
		if (!b)
			return;
		const t = cmul(m, [dw / sw, 0, 0, dh / sh, dx - sx * dw / sw, dy - sy * dh / sh]);
		const [x0, y0, x1, y1] = [Math.floor(sx + 1e-6), Math.floor(sy + 1e-6), Math.ceil(sx + sw - 1e-6), Math.ceil(sy + sh - 1e-6)];
		const all = x0 === 0 && y0 === 0 && x1 === p.w && y1 === p.h;
		let e = `<image x="${x0}" y="${y0}" width="${x1 - x0}" height="${y1 - y0}" preserveAspectRatio="none" href="b${b}"${all ? '' : ` data-crop="${x0} ${y0} ${x1} ${y1}"`}${this._d.smooth ? ' data-smooth="1"' : ''}${cmat(t)}${this._alpha()}/>`;
		if (Math.abs(x0 - sx) > 1e-6 || Math.abs(y0 - sy) > 1e-6 || Math.abs(x1 - sx - sw) > 1e-6 || Math.abs(y1 - sy - sh) > 1e-6) {
			const c = new CPath();
			rectpath(c, m, dx, dy, dw, dh);
			e = `<g data-clip="n${c.d()}">${e}</g>`;
		}
		this._put(e);
	}
	createImageData(a, b, c) {
		this._d.m;	// (of no context, it throws)
		if (arguments.length === 1) {
			if (!(a instanceof ImageData))
				throw new TypeError("Failed to execute 'createImageData': parameter 1 is not of type 'ImageData'.");
			return new ImageData(a.width, a.height, {colorSpace: a.colorSpace});
		}
		arity('createImageData', arguments, 2);
		[a, b] = [Math.abs(clong(a, 'createImageData')), Math.abs(clong(b, 'createImageData'))];
		if (!a || !b)
			throw domerr('IndexSizeError', 'The source width or height is 0.');
		return new ImageData(a, b, {colorSpace: cspace('ImageDataSettings', c, this._space)});
	}
	getImageData(x, y, w, h, opts) {
		arity('getImageData', arguments, 4);
		const colorSpace = cspace('ImageDataSettings', opts, this._space);
		[x, y, w, h] = [x, y, w, h].map((v) => clong(v, 'getImageData'));
		if (!w || !h)
			throw domerr('IndexSizeError', 'The source width or height is 0.');
		if (w < 0) { x += w; w = -w; }
		if (h < 0) { y += h; h = -h; }
		const s = this._s;
		s.flush();
		if (!s.open())
			return new ImageData(w, h, {colorSpace});
		const d = N.canvas('get', [s.id, x, y, w, h, CSPACES[colorSpace]]);
		if (d === null)
			throw domerr('SecurityError', 'The canvas has been tainted by cross-origin data.');
		if (d.length !== 4 * w * h)
			throw new RangeError("Failed to execute 'getImageData': Out of memory at ImageData creation");
		return new ImageData(d, w, h, {colorSpace});
	}
	putImageData(im, dx, dy, ...r) {
		arity('putImageData', arguments, 3);
		if (!(im instanceof ImageData))
			throw new TypeError("Failed to execute 'putImageData': parameter 1 is not of type 'ImageData'.");
		if (r.length !== 0 && r.length < 4)
			throw new TypeError("Failed to execute 'putImageData': 7 arguments required.");
		[dx, dy] = [clong(dx, 'putImageData'), clong(dy, 'putImageData')];
		let [x, y, w, h] = r.length ? r.slice(0, 4).map((v) => clong(v, 'putImageData')) : [0, 0, im.width, im.height];
		if (w < 0) { x += w; w = -w; }
		if (h < 0) { y += h; h = -h; }
		const s = this._s;
		s.flush();
		if (s.open()) {
			for (const u of s.users)
				u.flush();
			N.canvas('set', [s.id, dx, dy, im.width, im.height, dx + x, dy + y, w, h, CSPACES[im.colorSpace] || 0], im.data);
			s.later();
		}
	}

	// text
	get font() { return this._d.font; }
	set font(v) {
		// (font-size: math is medium here: a canvas's text is no formula)
		const f = cfont(str(v).replace(/^(\s*(?:(?:normal|italic|oblique|bold|bolder|lighter|small-caps|\d+)\s+)*)math(?=\s)/i, '$1medium'));
		if (!f)
			return;
		this._d.caps = /(^|\s)small-caps\s/.test(f) ? 'small-caps' : 'normal';
		// (a rem is the page's root's: an element's style is not asked with its page there)
		const g = /\drem\b/i.test(f) ? f.replace(/([-+]?[\d.]+(?:e[-+]?\d+)?)rem\b/gi, (all, v) => v * (document.documentElement ? parseFloat(computedstyle(nodeid(document.documentElement)).fontSize) : 16) + 'px') : f;
		const r = N.canvas('text', [this._node(), 0], 'font:' + g + '\u0000');
		// (as computed: its size in px; a system font as what it is)
		this._d.font = /^(?:caption|icon|menu|message-box|small-caption|status-bar)$/i.test(f) ? Math.round(r[0][6] * 1000) / 1000 + 'px sans-serif' : f.replace(/^((?:(?!\d+(?:\s|$))\S+\s+)*)400\s+(?=\S)/, '$1').replace(/(^|\s)(?:(?:xx-|x-)?(?:small|large)|xxx-large|medium|smaller|larger|(?:calc|min|max|clamp)\([^"']*\)|[-+.\de]+(?:[a-z]+|%))(?:\s*\/\s*\S+)?(?=\s+["a-z-])/i,
			(all, sp) => sp + Math.round(r[0][6] * 1000) / 1000 + 'px');
	}
	get textAlign() { return this._d.align; }
	set textAlign(v) { v = str(v); if (['start', 'end', 'left', 'right', 'center'].includes(v)) this._d.align = v; }
	get textBaseline() { return this._d.base; }
	set textBaseline(v) { v = str(v); if (['top', 'hanging', 'middle', 'alphabetic', 'ideographic', 'bottom'].includes(v)) this._d.base = v; }
	get direction() { return this._d.dir; }
	set direction(v) { v = str(v); if (['ltr', 'rtl', 'inherit'].includes(v)) this._d.dir = v; }
	get letterSpacing() { return this._d.letter; }
	set letterSpacing(v) { this._length('letter', v); }
	get wordSpacing() { return this._d.word; }
	set wordSpacing(v) { this._length('word', v); }
	_length(k, v) { v = str(v).trim(); if (/^[-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?(?:px|em|rem|ex|ch|ic|lh|rlh|cap|in|cm|mm|q|pt|pc|vw|vh|vi|vb|vmin|vmax)$/i.test(v)) this._d[k] = v.toLowerCase(); }
	get fontKerning() { return this._d.kern; }
	set fontKerning(v) { v = str(v); if (['auto', 'normal', 'none'].includes(v)) this._d.kern = v; }
	get fontStretch() { return this._d.stretch; }
	set fontStretch(v) { v = str(v); if (/^(?:(?:ultra-|extra-|semi-)?(?:condensed|expanded)|normal)$/.test(v)) this._d.stretch = v; }
	get fontVariantCaps() { return this._d.caps; }
	set fontVariantCaps(v) { v = str(v); if (/^(?:normal|small-caps|all-small-caps|petite-caps|all-petite-caps|unicase|titling-caps)$/.test(v)) this._d.caps = v; }
	get textRendering() { return this._d.render; }
	set textRendering(v) { v = str(v); if (['auto', 'optimizeSpeed', 'optimizeLegibility', 'geometricPrecision'].includes(v)) this._d.render = v; }
	get lang() { return this._d.lang; }
	set lang(v) { this._d.lang = str(v); }
	_rtl() {
		if (this._d.dir !== 'inherit')
			return this._d.dir === 'rtl';
		const c = this._c instanceof HTMLCanvasElement ? this._c : this._c._from;
		return c ? canvasrtl(c) : this._c._rtl !== undefined ? this._c._rtl
			: document.documentElement !== null && computedstyle(nodeid(document.documentElement)).direction === 'rtl';
	}
	// text set: [its measures, its glyphs' path, how far left of x it begins, how far below y its baseline is]
	_text(t) {
		const d = this._d, rtl = this._rtl();
		let c = `font:${d.font};letter-spacing:${d.letter};word-spacing:${d.word}`;
		if (d.kern !== 'auto') c += ';font-kerning:' + d.kern;
		if (d.stretch !== 'normal') c += ';font-stretch:' + d.stretch;
		if (d.caps !== 'normal') c += ';font-variant-caps:' + d.caps;
		const lang = (d.lang !== 'inherit' ? d.lang : this._c instanceof HTMLCanvasElement ? canvaslang(this._c) : this._c._from ? canvaslang(this._c._from) : this._c._lang || '').toLowerCase().split('-')[0];
		if (OTLANGS[lang]) c += `;font-language-override:"${OTLANGS[lang]}"`;
		const [m, p] = N.canvas('text', [this._node(), rtl ? 1 : 0], c + '\u0000' + str(t).replace(/[\t\n\v\f\r]/g, ' '));
		const a = d.align === 'start' ? (rtl ? 'right' : 'left') : d.align === 'end' ? (rtl ? 'left' : 'right') : d.align;
		const left = a === 'left' ? 0 : a === 'center' ? m[0] / 2 : m[0];
		const down = {top: m[3], hanging: m[11], middle: (m[3] - m[4]) / 2, alphabetic: 0, ideographic: m[12], bottom: -m[4]}[d.base];
		return [m, p, left, down];
	}
	measureText(t) {
		arity('measureText', arguments, 1);
		const [m, , left, down] = this._text(t);
		return new TextMetrics(KEY, {
			width: m[0],
			actualBoundingBoxLeft: left - m[7], actualBoundingBoxRight: m[9] - left,
			fontBoundingBoxAscent: m[1] - down, fontBoundingBoxDescent: m[2] + down,
			actualBoundingBoxAscent: -m[8] - down, actualBoundingBoxDescent: m[10] + down,
			emHeightAscent: m[3] - down, emHeightDescent: m[4] + down,
			hangingBaseline: m[11] - down, alphabeticBaseline: -down, ideographicBaseline: m[12] - down,
		});
	}
	fillText(t, x, y, max) { arity('fillText', arguments, 3); this._draw('fill', t, x, y, max); }
	strokeText(t, x, y, max) { arity('strokeText', arguments, 3); this._draw('stroke', t, x, y, max); }
	_draw(k, t, x, y, max) {
		[x, y] = [+x, +y];
		if (!finite(x, y) || max !== undefined && !(+max > 0) && !Number.isNaN(+max) || max !== undefined && !isFinite(+max))
			return;
		const [m, p, left, down] = this._text(t);
		if (!p)
			return;
		const sq = max !== undefined && m[0] > +max ? +max / m[0] : 1;
		const u = cmul(this._d.m, [sq, 0, 0, 1, x - left * sq, y + down]);
		const [f, strip] = this._paint(k, this._d[k], u);
		const e = `<path d="${p}"${k === 'fill' ? '' : ' fill="none"'}${f}${k === 'fill' ? '' : this._line()}${cmat(u)}${this._alpha()}/>`;
		this._put(strip ? `<g data-clip="${strip}">${e}</g>` : e);
	}
}
hidden(Context2D.prototype, PATHCALLS);
class CanvasRenderingContext2D extends Context2D {}
class OffscreenCanvasRenderingContext2D extends Context2D {}
// (each interface with what it does its own, as scripts that patch it look)
for (const C of [CanvasRenderingContext2D, OffscreenCanvasRenderingContext2D])
	for (const k of Reflect.ownKeys(Context2D.prototype))
		if (k !== 'constructor')
			defineProperty(C.prototype, k, {...Object.getOwnPropertyDescriptor(Context2D.prototype, k), enumerable: typeof k === 'string' && k[0] !== '_'});
for (const C of [CanvasRenderingContext2D, OffscreenCanvasRenderingContext2D])
	Object.setPrototypeOf(C.prototype, Object.prototype);

// shows an ImageBitmap as it is
class ImageBitmapRenderingContext {
	constructor(key, canvas, s) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_c: canvas, _s: s});
	}
	get canvas() { return this._c; }
	_clear() {}
	transferFromImageBitmap(b) {
		if (b !== null && !(b instanceof ImageBitmap))
			throw new TypeError("Failed to execute 'transferFromImageBitmap': parameter 1 is not of type 'ImageBitmap'.");
		if (b && !b._s)
			throw domerr('InvalidStateError', 'The input ImageBitmap has been detached');
		const s = this._s;
		if (b) {
			[s.w, s.h] = [b._s.w, b._s.h];
			s.give(b._s.take());
			b._s = null;
		} else
			s.drop();
		s.later();
	}
}

// ---- canvases ----

const CANVASES = new WeakMap();	// a canvas: {s: its surface, ctx, kind}
let drawnon = false;	// whether there has been one
function canvasof(c) { const o = CANVASES.get(c); return !o ? null : o.gone && o.off ? canvasof(o.off) : o.s; }
function cgetcontext(c, kind, opts, C2D) {
	kind = str(kind);
	if (kind !== '2d' && kind !== 'bitmaprenderer')
		return null;
	let o = CANVASES.get(c);
	if (o && o.gone)
		throw domerr('InvalidStateError', 'Cannot get context from a canvas that has transferred its control to offscreen.');
	if (o)
		return o.kind === kind ? o.ctx : null;
	const space = kind === '2d' && typeof opts === 'object' ? cspace('CanvasRenderingContext2DSettings', opts, 'srgb') : 'srgb';
	const s = new Surface(c.width, c.height, kind === '2d' && !!opts && typeof opts === 'object' && opts.alpha !== undefined && !opts.alpha);
	s.wide = space.startsWith('display-p3') ? 1 : 0;
	const from = c instanceof HTMLCanvasElement ? c : c._from;
	if (from)
		s.node = idof(from);
	else if (c._place)
		s.place = c;
	if (c._gone)
		throw domerr('InvalidStateError', 'The OffscreenCanvas is detached.');
	o = {s, kind, ctx: null, gone: false};
	o.ctx = kind === '2d' ? new C2D(KEY, c, s) : new ImageBitmapRenderingContext(KEY, c, s);
	o.ctx._space = space;
	if (kind === '2d' && opts && typeof opts === 'object') {
		const tm = opts.toneMapping, mode = tm === undefined || tm === null || tm.mode === undefined ? 'standard' : str(tm.mode);
		if (mode !== 'standard' && mode !== 'extended')
			throw new TypeError(`Failed to execute 'getContext': The provided value '${mode}' is not a valid enum value of type CanvasToneMappingMode.`);
		hidden(o.ctx, {_hints: {desynchronized: !!opts.desynchronized, willReadFrequently: !!opts.willReadFrequently}, _tone: mode});
	}
	CANVASES.set(c, o);
	drawnon = true;
	if (s.opaque)
		s.later();
	return o.ctx;
}
// a canvas's width or height was set: its bitmap is new, blank
function csized(c) {
	const o = CANVASES.get(c);
	if (!o || o.gone)
		return;
	o.s.drop();
	if (o.kind === '2d') {
		[o.s.w, o.s.h] = [Math.max(0, c.width | 0), Math.max(0, c.height | 0)];
		o.ctx._clear();
	}
	o.s.later();
}
// a canvas's bitmap as a file: [its bytes, the type it is], a PNG for a
// type that is not written (HTML 4.12.5.8)
function cblob(c, type, quality) {
	const s = canvasof(c) || new Surface(c.width, c.height, false);
	s.flush();
	type = type === undefined ? 'image/png' : lowascii(str(type));
	quality = typeof quality === 'number' && quality >= 0 && quality <= 1 ? quality : 0.92;
	let d = undefined;
	if (s.open() && type === 'image/jpeg')
		d = N.canvas('jpeg', [s.id, Math.max(1, Math.round(quality * 100))]);
	if (d === undefined || d && !d.length) {	// (or could not be)
		type = 'image/png';
		d = s.open() ? N.canvas('png', [s.id]) : undefined;
	}
	if (d === null)
		throw domerr('SecurityError', 'Tainted canvases may not be exported.');
	return [d, type];
}
// a source, or a part of it, as a bitmap of its own
async function createImageBitmap(im, ...a) {
	let opts = {};
	if (a.length && typeof a[a.length - 1] === 'object' && a[a.length - 1] !== null)
		opts = a.pop();
	const all = a.length === 0;
	let p = null, el = null;
	// (what is wrong with these is known at once, before the picture is)
	if (!all && !(a[2] | 0))
		throw new RangeError('The crop rect width is 0.');
	if (!all && !(a[3] | 0))
		throw new RangeError('The crop rect height is 0.');
	if (opts.resizeWidth !== undefined && !(opts.resizeWidth >>> 0) || opts.resizeHeight !== undefined && !(opts.resizeHeight >>> 0))
		throw domerr('InvalidStateError', 'The resize width or height is 0.');
	if (im instanceof Blob) {
		const url = 'data:' + (im.type || 'image/png') + ';base64,' + btoa(bytestr(im._b));
		p = cpicture(0, url, url, 0, 0, false);
		if (!p) {
			await 0;
			await 0;	// (told later than the caller's next microtask, as what comes of one is)
			throw domerr('InvalidStateError', 'The source image could not be decoded.');
		}
		el = url;
	} else if (im instanceof ImageData) {
		const s = new Surface(im.width, im.height, false);
		if (s.open())
			N.canvas('set', [s.id, 0, 0, im.width, im.height, 0, 0, im.width, im.height, CSPACES[im.colorSpace] || 0], im.data);
		p = {b: s, w: im.width, h: im.height};
	} else {
		if (im instanceof HTMLImageElement) {
			el = im;
			if (!connected(idof(im)) || N.image(idof(im))[0] === 0)
				await im.decode().catch(() => {});
		}
		p = csource(im, null, 'createImageBitmap');
		if (!p || el && im.complete && (im.naturalWidth === 0 || im.naturalHeight === 0))
			throw domerr('InvalidStateError', 'The source image could not be decoded.');
	}
	let [x, y, w, h] = all ? [0, 0, p.w, p.h] : a.map((v) => v | 0);
	if (!w || !h)
		throw domerr('InvalidStateError', 'The source image has no size.');
	if (w < 0) { x += w; w = -w; }
	if (h < 0) { y += h; h = -h; }
	let [rw, rh] = [opts.resizeWidth, opts.resizeHeight];
	if (rw === undefined)
		rw = rh === undefined ? w : Math.ceil(w * rh / h);
	if (rh === undefined)
		rh = Math.ceil(h * rw / w);
	const s = new Surface(rw, rh, false), flip = opts.imageOrientation === 'flipY';
	const t = [rw / w, 0, 0, (flip ? -rh : rh) / h, -x * rw / w, flip ? rh + y * rh / h : -y * rh / h];
	s.add(`<image width="${p.w}" height="${p.h}" preserveAspectRatio="none" href="b${s.use(p.b)}"${opts.resizeQuality === 'pixelated' ? '' : ' data-smooth="1"'}${cmat(t)}/>`);
	s.flush();
	// (told later than the caller's next microtask)
	await 0;
	await 0;
	return new ImageBitmap(KEY, s, all && !flip && rw === w && rh === h && el instanceof HTMLImageElement ? el : null);
}

class OffscreenCanvas extends EventTarget {
	constructor(w, h) {
		super();
		arity('OffscreenCanvas', arguments, 2);
		hidden(this, {_w: cdim(w), _h: cdim(h), _from: null, _gone: false, _lang: N.attr(rootel(), 'lang') || ''});	// (and _place, _rtl: worker.js's takecanvas)
	}
	get width() { return this._w; }
	set width(v) { this._w = cdim(v); csized(this); this._told(); }
	get height() { return this._h; }
	set height(v) { this._h = cdim(v); csized(this); this._told(); }
	_told() {	// the size, to the element it draws for
		if (this._from) {
			N.setattr(idof(this._from), 'width', str(this._w));
			N.setattr(idof(this._from), 'height', str(this._h));
		}
	}
	getContext(k, opts) {
		if (!['2d', 'webgl', 'webgl2', 'bitmaprenderer', 'webgpu'].includes(str(k)))
			throw new TypeError(`Failed to execute 'getContext' on 'OffscreenCanvas': The provided value '${k}' is not a valid enum value of type OffscreenRenderingContextType.`);
		return cgetcontext(this, k, opts, OffscreenCanvasRenderingContext2D);
	}
	transferToImageBitmap() {
		const o = CANVASES.get(this);
		if (!o || o.kind !== '2d')
			throw domerr('InvalidStateError', 'Cannot transfer an ImageBitmap from an OffscreenCanvas with no context');
		const s = new Surface(o.s.w, o.s.h, false);
		s.give(o.s.take());
		return new ImageBitmap(KEY, s);
	}
	convertToBlob(opts) {
		try {
			strictly(this, OffscreenCanvas);
			if (this._gone)
				throw domerr('InvalidStateError', 'The OffscreenCanvas is detached.');
			const {type: ty, quality: q} = opts || {}, [d, type] = cblob(this, ty, q);
			if (!d)
				return Promise.reject(domerr('IndexSizeError', 'The canvas has no pixels.'));
			return Promise.resolve(new Blob([d], {type}));
		} catch (e) {
			return Promise.reject(e);
		}
	}
}
// mix-blend-mode's values, by style(2)'s numbers
const BLENDS = ['', 'multiply', 'screen', 'overlay', 'darken', 'lighten', 'color-dodge', 'color-burn', 'hard-light', 'soft-light', 'difference', 'exclusion', 'hue', 'saturation', 'color', 'luminosity', 'lighter'];
function cdim(v) {
	v = +v;
	if (!isFinite(v) || v < 0 || v > 4294967295)
		throw new TypeError("Failed to construct 'OffscreenCanvas': Value is outside the 'unsigned long long' value range.");
	return Math.floor(v);
}

shownin(OffscreenCanvas.prototype, geomethods);
defineProperty(HTMLCanvasElement.prototype, 'content', {get() { return N.attr(idof(this), 'content') === 'drawable' ? 'drawable' : ''; }, set(v) { setattr(idof(this), 'content', str(v)); }, enumerable: true, configurable: true});
shownin(HTMLCanvasElement.prototype, {
	requestPaint() { cpaint(this, []); },
	captureElementImage(el) {
		if (!(el instanceof Element))
			throw new TypeError("Failed to execute 'captureElementImage' on 'HTMLCanvasElement': parameter 1 is not of type 'Element'.");
		const got = celement(this, el, 'captureElementImage', [0, 0, 0, 0]);
		if (!got)
			throw domerr('InvalidStateError', "Failed to execute 'captureElementImage' on 'HTMLCanvasElement': The element is not painted.");
		return new ElementImage(KEY, ...got, [idof(this), idof(el)]);
	},
	...geomethods,
	getContext(k, opts) {
		arity('getContext', arguments, 1);
		return cgetcontext(this, k, opts, CanvasRenderingContext2D);
	},
	toDataURL(ty, q) {
		const [d, type] = cblob(this, ty, q);
		return d ? 'data:' + type + ';base64,' + btoa(bytestr(d)) : 'data:,';
	},
	toBlob(cb, ty, q) {
		arity('toBlob', arguments, 1);
		const [d, type] = cblob(this, ty, q);
		setTimeout(() => cb(d ? new Blob([d], {type}) : null), 0);
	},
	transferControlToOffscreen() {
		if (CANVASES.get(this))
			throw domerr('InvalidStateError', 'Cannot transfer control from a canvas that has a rendering context.');
		const o = new OffscreenCanvas(this.width, this.height);
		o._from = this;
		CANVASES.set(this, {s: null, kind: '', ctx: null, gone: true, off: o});
		return o;
	},
});
handlerprops(OffscreenCanvas.prototype, ['contextlost', 'contextrestored']);
globals({CanvasRenderingContext2D, OffscreenCanvasRenderingContext2D, ImageBitmapRenderingContext, CanvasGradient, CanvasPattern, Path2D,
	ElementImage, ElementGeometryUpdateEvent, CanvasPaintEvent, ImageData, ImageBitmap, TextMetrics, OffscreenCanvas, createImageBitmap});
