// Geometry Interfaces (put into dom.js): DOMPoint, DOMRect, DOMQuad and
// DOMMatrix.  A matrix is sixteen numbers, m11 to m44, a column after
// another, and whether it is flat (is2D).

// what a class keeps of its own is read and written by these, which
// refuse an object that is none
let pointof, rectof, matof, isflat, setmat;

const geodict = (o, what) => {	// an argument that is a dictionary
	if (o === undefined || o === null)
		return {};
	if (typeof o !== 'object' && typeof o !== 'function')
		throw new TypeError("The provided value is not of type '" + what + "'.");
	return o;
};
const dictnum = (o, k, d) => { const v = o[k]; return v === undefined ? d : +v; };
const dompoint = (o) => { o = geodict(o, 'DOMPointInit'); const w = dictnum(o, 'w', 1); return [dictnum(o, 'x', 0), dictnum(o, 'y', 0), dictnum(o, 'z', 0), w]; };
const domrect = (o) => { o = geodict(o, 'DOMRectInit'); const h = dictnum(o, 'height', 0), w = dictnum(o, 'width', 0); return [dictnum(o, 'x', 0), dictnum(o, 'y', 0), w, h]; };

class DOMPointReadOnly {
	#v;
	static { pointof = (o) => o.#v; }
	constructor(x = 0, y = 0, z = 0, w = 1) { this.#v = [+x, +y, +z, +w]; }
	get x() { return this.#v[0]; }
	get y() { return this.#v[1]; }
	get z() { return this.#v[2]; }
	get w() { return this.#v[3]; }
	matrixTransform(matrix = {}) { return matpoint(matinit(matrix)[0], this.#v); }
	toJSON() { const [x, y, z, w] = this.#v; return {x, y, z, w}; }
	static fromPoint(other = {}) { return new DOMPointReadOnly(...dompoint(other)); }
}
class DOMPoint extends DOMPointReadOnly {
	get x() { return pointof(this)[0]; }
	set x(v) { pointof(this)[0] = +v; }
	get y() { return pointof(this)[1]; }
	set y(v) { pointof(this)[1] = +v; }
	get z() { return pointof(this)[2]; }
	set z(v) { pointof(this)[2] = +v; }
	get w() { return pointof(this)[3]; }
	set w(v) { pointof(this)[3] = +v; }
	static fromPoint(other = {}) { return new DOMPoint(...dompoint(other)); }
}

class DOMRectReadOnly {
	#v;
	static { rectof = (o) => o.#v; }
	constructor(x = 0, y = 0, width = 0, height = 0) { this.#v = [+x, +y, +width, +height]; }
	get x() { return this.#v[0]; }
	get y() { return this.#v[1]; }
	get width() { return this.#v[2]; }
	get height() { return this.#v[3]; }
	get top() { const v = this.#v; return Math.min(v[1], v[1] + v[3]); }
	get right() { const v = this.#v; return Math.max(v[0], v[0] + v[2]); }
	get bottom() { const v = this.#v; return Math.max(v[1], v[1] + v[3]); }
	get left() { const v = this.#v; return Math.min(v[0], v[0] + v[2]); }
	toJSON() {
		const [x, y, width, height] = this.#v;
		return {x, y, width, height, top: Math.min(y, y + height), right: Math.max(x, x + width), bottom: Math.max(y, y + height), left: Math.min(x, x + width)};
	}
	static fromRect(other = {}) { return new DOMRectReadOnly(...domrect(other)); }
}
class DOMRect extends DOMRectReadOnly {
	get x() { return rectof(this)[0]; }
	set x(v) { rectof(this)[0] = +v; }
	get y() { return rectof(this)[1]; }
	set y(v) { rectof(this)[1] = +v; }
	get width() { return rectof(this)[2]; }
	set width(v) { rectof(this)[2] = +v; }
	get height() { return rectof(this)[3]; }
	set height(v) { rectof(this)[3] = +v; }
	static fromRect(other = {}) { return new DOMRect(...domrect(other)); }
}
class DOMRectList {
	#l;
	constructor(k, l) {
		if (k !== KEY)
			throw new TypeError('Illegal constructor');
		this.#l = l;
		for (let i = 0; i < l.length; i++)
			defineProperty(this, i, {value: l[i], enumerable: true, configurable: true});
	}
	get length() { return this.#l.length; }
	item(index) { opneeds('item', 'DOMRectList', 1, arguments.length); return this.#l[index >>> 0] || null; }
}
hidden(DOMRectList.prototype, {[Symbol.iterator]: Array.prototype.values});

class DOMQuad {
	#p;
	constructor(p1 = {}, p2 = {}, p3 = {}, p4 = {}) { this.#p = [p1, p2, p3, p4].map((p) => new DOMPoint(...dompoint(p))); }
	get p1() { return this.#p[0]; }
	get p2() { return this.#p[1]; }
	get p3() { return this.#p[2]; }
	get p4() { return this.#p[3]; }
	getBounds() {
		const v = this.#p.map(pointof), xs = v.map((p) => p[0]), ys = v.map((p) => p[1]), x = Math.min(...xs), y = Math.min(...ys);
		return new DOMRect(x, y, Math.max(...xs) - x, Math.max(...ys) - y);
	}
	toJSON() { const [p1, p2, p3, p4] = this.#p; return {p1, p2, p3, p4}; }
	static fromRect(other = {}) {
		const [x, y, w, h] = domrect(other);
		return new DOMQuad({x, y}, {x: x + w, y}, {x: x + w, y: y + h}, {x, y: y + h});
	}
	static fromQuad(other = {}) {
		other = geodict(other, 'DOMQuadInit');
		return new DOMQuad(other.p1, other.p2, other.p3, other.p4);
	}
}

const IDENT = () => [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];
const from6 = (v) => [v[0], v[1], 0, 0, v[2], v[3], 0, 0, 0, 0, 1, 0, v[4], v[5], 0, 1];
const matmul = (a, b) => {
	const r = new Array(16);
	for (let c = 0; c < 16; c += 4)
		for (let k = 0; k < 4; k++)
			r[c + k] = a[k] * b[c] + a[4 + k] * b[c + 1] + a[8 + k] * b[c + 2] + a[12 + k] * b[c + 3];
	return r;
};
function matabout(x, y, z, d) {	// a turn of d degrees about an axis
	const l = Math.hypot(x, y, z);
	if (!l)
		return IDENT();
	[x, y, z] = [x / l, y / l, z / l];
	const q = ((d % 360) + 360) % 360, cos = q === 90 || q === 270 ? 0 : Math.cos(q * Math.PI / 180), sin = q === 180 ? 0 : Math.sin(q * Math.PI / 180), t = 1 - cos;
	return [x * x + (1 - x * x) * cos, t * x * y + sin * z, t * x * z - sin * y, 0, t * x * y - sin * z, y * y + (1 - y * y) * cos, t * y * z + sin * x, 0, t * x * z + sin * y, t * y * z - sin * x, z * z + (1 - z * z) * cos, 0, 0, 0, 0, 1];
}

const mattan = (d) => Math.tan(d * Math.PI / 180);
const matmove = (x, y, z) => { const t = IDENT(); (t[12] = x, t[13] = y, t[14] = z); return t; };
const matpoint = (m, [x, y, z, w]) => new DOMPoint(m[0] * x + m[4] * y + m[8] * z + m[12] * w, m[1] * x + m[5] * y + m[9] * z + m[13] * w,
	m[2] * x + m[6] * y + m[10] * z + m[14] * w, m[3] * x + m[7] * y + m[11] * z + m[15] * w);
const NOMATRIX = () => new Array(16).fill(NaN);
function matinverse(m, flat) {	// null: it has none
	if (flat) {
		const det = m[0] * m[5] - m[1] * m[4];
		return det && isFinite(det) ? from6([m[5] / det, -m[1] / det, -m[4] / det, m[0] / det, (m[4] * m[13] - m[5] * m[12]) / det, (m[1] * m[12] - m[0] * m[13]) / det]) : null;
	}
	// a general 4x4 inverse by cofactors
	const inv = new Array(16);
	inv[0] = m[5]*m[10]*m[15]-m[5]*m[11]*m[14]-m[9]*m[6]*m[15]+m[9]*m[7]*m[14]+m[13]*m[6]*m[11]-m[13]*m[7]*m[10];
	inv[4] = -m[4]*m[10]*m[15]+m[4]*m[11]*m[14]+m[8]*m[6]*m[15]-m[8]*m[7]*m[14]-m[12]*m[6]*m[11]+m[12]*m[7]*m[10];
	inv[8] = m[4]*m[9]*m[15]-m[4]*m[11]*m[13]-m[8]*m[5]*m[15]+m[8]*m[7]*m[13]+m[12]*m[5]*m[11]-m[12]*m[7]*m[9];
	inv[12] = -m[4]*m[9]*m[14]+m[4]*m[10]*m[13]+m[8]*m[5]*m[14]-m[8]*m[6]*m[13]-m[12]*m[5]*m[10]+m[12]*m[6]*m[9];
	inv[1] = -m[1]*m[10]*m[15]+m[1]*m[11]*m[14]+m[9]*m[2]*m[15]-m[9]*m[3]*m[14]-m[13]*m[2]*m[11]+m[13]*m[3]*m[10];
	inv[5] = m[0]*m[10]*m[15]-m[0]*m[11]*m[14]-m[8]*m[2]*m[15]+m[8]*m[3]*m[14]+m[12]*m[2]*m[11]-m[12]*m[3]*m[10];
	inv[9] = -m[0]*m[9]*m[15]+m[0]*m[11]*m[13]+m[8]*m[1]*m[15]-m[8]*m[3]*m[13]-m[12]*m[1]*m[11]+m[12]*m[3]*m[9];
	inv[13] = m[0]*m[9]*m[14]-m[0]*m[10]*m[13]-m[8]*m[1]*m[14]+m[8]*m[2]*m[13]+m[12]*m[1]*m[10]-m[12]*m[2]*m[9];
	inv[2] = m[1]*m[6]*m[15]-m[1]*m[7]*m[14]-m[5]*m[2]*m[15]+m[5]*m[3]*m[14]+m[13]*m[2]*m[7]-m[13]*m[3]*m[6];
	inv[6] = -m[0]*m[6]*m[15]+m[0]*m[7]*m[14]+m[4]*m[2]*m[15]-m[4]*m[3]*m[14]-m[12]*m[2]*m[7]+m[12]*m[3]*m[6];
	inv[10] = m[0]*m[5]*m[15]-m[0]*m[7]*m[13]-m[4]*m[1]*m[15]+m[4]*m[3]*m[13]+m[12]*m[1]*m[7]-m[12]*m[3]*m[5];
	inv[14] = -m[0]*m[5]*m[14]+m[0]*m[6]*m[13]+m[4]*m[1]*m[14]-m[4]*m[2]*m[13]-m[12]*m[1]*m[6]+m[12]*m[2]*m[5];
	inv[3] = -m[1]*m[6]*m[11]+m[1]*m[7]*m[10]+m[5]*m[2]*m[11]-m[5]*m[3]*m[10]-m[9]*m[2]*m[7]+m[9]*m[3]*m[6];
	inv[7] = m[0]*m[6]*m[11]-m[0]*m[7]*m[10]-m[4]*m[2]*m[11]+m[4]*m[3]*m[10]+m[8]*m[2]*m[7]-m[8]*m[3]*m[6];
	inv[11] = -m[0]*m[5]*m[11]+m[0]*m[7]*m[9]+m[4]*m[1]*m[11]-m[4]*m[3]*m[9]-m[8]*m[1]*m[7]+m[8]*m[3]*m[5];
	inv[15] = m[0]*m[5]*m[10]-m[0]*m[6]*m[9]-m[4]*m[1]*m[10]+m[4]*m[2]*m[9]+m[8]*m[1]*m[6]-m[8]*m[2]*m[5];
	const det = m[0] * inv[0] + m[1] * inv[4] + m[2] * inv[8] + m[3] * inv[12];
	return det && isFinite(det) ? inv.map((x) => x / det) : null;
}

const MKEYS = ['m11', 'm12', 'm13', 'm14', 'm21', 'm22', 'm23', 'm24', 'm31', 'm32', 'm33', 'm34', 'm41', 'm42', 'm43', 'm44'];

function mparse(s) {	// a transform list as a matrix: six numbers, or sixteen if any of it is not flat
	const text = str(s), bad = () => domerr('SyntaxError', "Failed to parse '" + text + "' as a transform list.");
	if (text === '')
		return [1, 0, 0, 1, 0, 0];
	s = text.replace(/\/\*[^]*?\*\//g, '').trim();
	if (s.toLowerCase() === 'none')
		return [1, 0, 0, 1, 0, 0];
	if (s === '')
		throw bad();
	const PX = {px: 1, in: 96, cm: 96 / 2.54, mm: 96 / 25.4, q: 96 / 101.6, pt: 4 / 3, pc: 16}, DEG = {deg: 1, grad: 0.9, rad: 180 / Math.PI, turn: 360};
	let m = IDENT(), flat = true, at = 0;
	const re = /\s*([A-Za-z0-9]+)\(((?:[^()]|\((?:[^()]|\([^()]*\))*\))*)\)\s*/y;
	while (at < s.length) {
		re.lastIndex = at;
		const f = re.exec(s);
		if (!f)
			throw bad();
		at = re.lastIndex;
		const a = topcommas(f[2]).map((x) => x.trim()), n = a.length;
		const read = (x, units, bare) => {
			if (x.includes('('))	// (calc() and its kin)
				try { return inunits(CSSNumericValue.parse(x), units === PX ? 'px' : units === DEG ? 'deg' : 'number'); } catch { throw bad(); }
			const c = /^([-+]?(?:\d*\.\d+|\d+)(?:e[-+]?\d+)?)([a-z]*)$/i.exec(x), u = c ? c[2].toLowerCase() : '';
			if (!c || u === '' && !bare && +c[1] !== 0 || u !== '' && (!units || units[u] === undefined))
				throw bad();
			return u === '' ? +c[1] : c[1] * units[u];
		};
		const len = (x) => read(x, PX), ang = (x) => read(x, DEG), num = (x) => x.endsWith('%') ? read(x.slice(0, -1), null, true) / 100 : read(x, null, true);
		const want = (...l) => { if (!l.includes(n)) throw bad(); }, solid = (...l) => { (want(...l), flat = false); };
		const t = IDENT(), tan = (x) => Math.tan(ang(x) * Math.PI / 180);
		let r = t;
		switch (f[1].toLowerCase()) {
		case 'matrix': want(6); [t[0], t[1], t[4], t[5], t[12], t[13]] = a.map(num); break;
		case 'matrix3d': solid(16); r = a.map(num); break;
		case 'translate': want(1, 2); (t[12] = len(a[0]), t[13] = n > 1 ? len(a[1]) : 0); break;
		case 'translatex': want(1); t[12] = len(a[0]); break;
		case 'translatey': want(1); t[13] = len(a[0]); break;
		case 'translatez': solid(1); t[14] = len(a[0]); break;
		case 'translate3d': solid(3); [t[12], t[13], t[14]] = a.map(len); break;
		case 'scale': want(1, 2); (t[0] = num(a[0]), t[5] = n > 1 ? num(a[1]) : t[0]); break;
		case 'scalex': want(1); t[0] = num(a[0]); break;
		case 'scaley': want(1); t[5] = num(a[0]); break;
		case 'scalez': solid(1); t[10] = num(a[0]); break;
		case 'scale3d': solid(3); [t[0], t[5], t[10]] = a.map(num); break;
		case 'rotate': want(1); r = matabout(0, 0, 1, ang(a[0])); break;
		case 'rotatex': solid(1); r = matabout(1, 0, 0, ang(a[0])); break;
		case 'rotatey': solid(1); r = matabout(0, 1, 0, ang(a[0])); break;
		case 'rotatez': solid(1); r = matabout(0, 0, 1, ang(a[0])); break;
		case 'rotate3d': solid(4); r = matabout(num(a[0]), num(a[1]), num(a[2]), ang(a[3])); break;
		case 'skew': want(1, 2); (t[4] = tan(a[0]), t[1] = n > 1 ? tan(a[1]) : 0); break;
		case 'skewx': want(1); t[4] = tan(a[0]); break;
		case 'skewy': want(1); t[1] = tan(a[0]); break;
		case 'perspective':
			solid(1);
			if (a[0].toLowerCase() !== 'none') {
				const p = len(a[0]);
				if (p < 0)
					throw bad();
				t[11] = -1 / Math.max(p, 1);
			}
			break;
		default: throw bad();
		}
		m = matmul(m, r);
	}
	return flat ? [m[0], m[1], m[4], m[5], m[12], m[13]] : m;
}

// a DOMMatrix2DInit's six numbers, a member's two names agreeing
// ("validate and fixup (2D)")
function flat2d(o) {
	o = geodict(o, 'DOMMatrix2DInit');
	const v = ['a', 'b', 'c', 'd', 'e', 'f', 'm11', 'm12', 'm21', 'm22', 'm41', 'm42'].map((k) => dictnum(o, k));
	return v.slice(0, 6).map((x, i) => {
		const y = v[i + 6];
		if (x !== undefined && y !== undefined && x !== y && !(x !== x && y !== y))
			throw new TypeError("The '" + 'abcdef'[i] + "' property should equal the '" + ['m11', 'm12', 'm21', 'm22', 'm41', 'm42'][i] + "' property.");
		return y ?? x ?? (i === 0 || i === 3 ? 1 : 0);
	});
}
const DEEP = [2, 3, 6, 7, 8, 9, 10, 11, 14, 15];	// the places a flat matrix has nothing in: 0, and 1 at 10 and 15
const deep = (i, x) => x !== (i === 10 || i === 15 ? 1 : 0);
function matinit(o) {	// a DOMMatrixInit's [numbers, flat]
	if (o instanceof DOMMatrixReadOnly)
		return [matof(o), isflat(o)];
	const m = from6(flat2d(o));
	o = geodict(o);
	let flat = o.is2D, far = false;
	for (const i of DEEP)
		(m[i] = dictnum(o, MKEYS[i], m[i]), far ||= deep(i, m[i]));
	if (flat !== undefined && flat && far)
		throw new TypeError("The 'is2D' member is true but the input matrix is a 3D matrix.");
	return [m, flat === undefined ? !far : !!flat];
}

class DOMMatrixReadOnly {
	#m;
	#flat = true;
	static {
		matof = (o) => o.#m;
		isflat = (o) => o.#flat;
		setmat = (o, m, flat) => { (o.#m, o.#m = m, o.#flat = flat); return o; };
	}
	constructor(init = undefined) {
		let v = [1, 0, 0, 1, 0, 0];
		if (init !== undefined) {
			if (init !== null && (typeof init === 'object' || typeof init === 'function') && init[Symbol.iterator] !== undefined && init[Symbol.iterator] !== null)
				v = Array.from(init, Number);
			else if (INWORKER)
				throw new TypeError("Failed to construct '" + new.target.name + "': DOMMatrix can't be constructed with strings on workers.");
			else
				v = mparse(init);
		}
		if (v.length !== 6 && v.length !== 16)
			throw new TypeError("Failed to construct '" + new.target.name + "': The sequence must contain 6 elements for a 2D matrix or 16 elements for a 3D matrix.");
		this.#m = v.length === 6 ? from6(v) : v;
		this.#flat = v.length === 6;
	}
	get is2D() { return this.#flat; }
	get isIdentity() { return this.#m.every((x, k) => x === (k % 5 === 0 ? 1 : 0)); }
	translate(tx = 0, ty = 0, tz = 0) { return matcopy(this).translateSelf(tx, ty, tz); }
	scale(scaleX = 1, scaleY = undefined, scaleZ = 1, originX = 0, originY = 0, originZ = 0) { return matcopy(this).scaleSelf(scaleX, scaleY, scaleZ, originX, originY, originZ); }
	scaleNonUniform(scaleX = 1, scaleY = 1) { return matcopy(this).scaleSelf(scaleX, scaleY); }
	scale3d(scale = 1, originX = 0, originY = 0, originZ = 0) { return matcopy(this).scale3dSelf(scale, originX, originY, originZ); }
	rotate(rotX = 0, rotY = undefined, rotZ = undefined) { return matcopy(this).rotateSelf(rotX, rotY, rotZ); }
	rotateFromVector(x = 0, y = 0) { return matcopy(this).rotateFromVectorSelf(x, y); }
	rotateAxisAngle(x = 0, y = 0, z = 0, angle = 0) { return matcopy(this).rotateAxisAngleSelf(x, y, z, angle); }
	skewX(sx = 0) { return matcopy(this).skewXSelf(sx); }
	skewY(sy = 0) { return matcopy(this).skewYSelf(sy); }
	multiply(other = {}) { return matcopy(this).multiplySelf(other); }
	flipX() { return matthen(matcopy(this), from6([-1, 0, 0, 1, 0, 0]), true); }
	flipY() { return matthen(matcopy(this), from6([1, 0, 0, -1, 0, 0]), true); }
	inverse() { return matcopy(this).invertSelf(); }
	transformPoint(point = {}) { return matpoint(this.#m, dompoint(point)); }
	toFloat32Array() { return new Float32Array(this.#m); }
	toFloat64Array() { return new Float64Array(this.#m); }
	toString() {
		const m = this.#m;
		if (!m.every(isFinite))
			throw domerr('InvalidStateError', "Failed to execute 'toString' on 'DOMMatrixReadOnly': DOMMatrix with NaN or Infinity values cannot be serialized.");
		return this.#flat ? 'matrix(' + [m[0], m[1], m[4], m[5], m[12], m[13]].join(', ') + ')' : 'matrix3d(' + m.join(', ') + ')';
	}
	toJSON() {
		const m = this.#m, o = {a: m[0], b: m[1], c: m[4], d: m[5], e: m[12], f: m[13]};
		MKEYS.forEach((k, i) => { o[k] = m[i]; });
		(o.is2D = this.#flat, o.isIdentity = this.isIdentity);
		return o;
	}
	static fromMatrix(other = {}) { return setmat(new DOMMatrixReadOnly(), ...matinit(other).map((x, i) => i ? x : x.slice())); }
	static fromFloat32Array(array32) { return new DOMMatrixReadOnly(floats('fromFloat32Array', array32, Float32Array, arguments.length)); }
	static fromFloat64Array(array64) { return new DOMMatrixReadOnly(floats('fromFloat64Array', array64, Float64Array, arguments.length)); }
}
class DOMMatrix extends DOMMatrixReadOnly {
	multiplySelf(other = {}) { matof(this); return matthen(this, ...matinit(other)); }
	preMultiplySelf(other = {}) {
		matof(this);
		const [m, flat] = matinit(other);
		return setmat(this, matmul(m, matof(this)), isflat(this) && flat);
	}
	translateSelf(tx = 0, ty = 0, tz = 0) { matof(this); tz = +tz; return matthen(this, matmove(+tx, +ty, tz), tz === 0); }
	scaleSelf(scaleX = 1, scaleY = undefined, scaleZ = 1, originX = 0, originY = 0, originZ = 0) {
		matof(this);
		const x = +scaleX, y = scaleY === undefined ? x : +scaleY, z = +scaleZ;
		(originX = +originX, originY = +originY, originZ = +originZ);
		const s = [x, 0, 0, 0, 0, y, 0, 0, 0, 0, z, 0, 0, 0, 0, 1], flat = z === 1 && originZ === 0;
		if (!originX && !originY && !originZ)
			return matthen(this, s, flat);
		return matthen(this, matmul(matmul(matmove(originX, originY, originZ), s), matmove(-originX, -originY, -originZ)), flat);
	}
	scale3dSelf(scale = 1, originX = 0, originY = 0, originZ = 0) { matof(this); scale = +scale; return this.scaleSelf(scale, scale, scale, originX, originY, originZ); }
	rotateSelf(rotX = 0, rotY = undefined, rotZ = undefined) {
		matof(this);
		let x = +rotX, y = rotY === undefined ? 0 : +rotY, z = rotZ === undefined ? 0 : +rotZ;
		if (rotY === undefined && rotZ === undefined)
			(z = x, x = 0);
		let m = matabout(0, 0, 1, z);
		if (y)
			m = matmul(m, matabout(0, 1, 0, y));
		if (x)
			m = matmul(m, matabout(1, 0, 0, x));
		return matthen(this, m, x === 0 && y === 0);
	}
	rotateFromVectorSelf(x = 0, y = 0) { matof(this); (x = +x, y = +y); return x === 0 && y === 0 ? this : matthen(this, matabout(0, 0, 1, Math.atan2(y, x) * 180 / Math.PI), true); }
	rotateAxisAngleSelf(x = 0, y = 0, z = 0, angle = 0) { matof(this); (x = +x, y = +y, z = +z, angle = +angle); return matthen(this, matabout(x, y, z, angle), x === 0 && y === 0); }
	skewXSelf(sx = 0) { matof(this); return matthen(this, from6([1, 0, mattan(+sx), 1, 0, 0]), true); }
	skewYSelf(sy = 0) { matof(this); return matthen(this, from6([1, mattan(+sy), 0, 1, 0, 0]), true); }
	invertSelf() { const m = matinverse(matof(this), isflat(this)); return setmat(this, m || NOMATRIX(), !!m && isflat(this)); }
	setMatrixValue(transformList) {
		opneeds('setMatrixValue', 'DOMMatrix', 1, arguments.length);
		matof(this);
		const v = mparse(transformList);
		return setmat(this, v.length === 6 ? from6(v) : v, v.length === 6);
	}
	static fromMatrix(other = {}) { return setmat(new DOMMatrix(), ...matinit(other).map((x, i) => i ? x : x.slice())); }
	static fromFloat32Array(array32) { return new DOMMatrix(floats('fromFloat32Array', array32, Float32Array, arguments.length)); }
	static fromFloat64Array(array64) { return new DOMMatrix(floats('fromFloat64Array', array64, Float64Array, arguments.length)); }
}
const matcopy = (o) => setmat(new DOMMatrix(), matof(o).slice(), isflat(o));
const matthen = (o, m, flat) => setmat(o, matmul(matof(o), m), isflat(o) && flat);
function floats(op, a, C, n) {
	opneeds(op, 'DOMMatrix', 1, n);
	if (!(a instanceof C))
		throw new TypeError("Failed to execute '" + op + "' on 'DOMMatrix': parameter 1 is not of type '" + C.name + "'.");
	return a;
}
for (const [k, i] of [['a', 0], ['b', 1], ['c', 4], ['d', 5], ['e', 12], ['f', 13], ...MKEYS.map((k, i) => [k, i])]) {
	const {get} = getter(k, function () { return matof(this)[i]; });
	defineProperty(DOMMatrixReadOnly.prototype, k, {get, set: undefined, enumerable: true, configurable: true});
	defineProperty(DOMMatrix.prototype, k, {get: getter(k, function () { return matof(this)[i]; }).get, set: setter(k, function (v) {
		(matof(this)[i] = v = +v, DEEP.includes(i) && deep(i, v) && setmat(this, matof(this), false));
	}), enumerable: true, configurable: true});
}
if (INWORKER)	// (a document's alone: they have to do with CSS)
	(delete DOMMatrixReadOnly.prototype.toString, delete DOMMatrix.prototype.setMatrixValue);

// one of these made again, for a message (null: v is none)
function geoclone(v) {
	if (v instanceof DOMPointReadOnly)
		return new (v instanceof DOMPoint ? DOMPoint : DOMPointReadOnly)(...pointof(v));
	if (v instanceof DOMRectReadOnly)
		return new (v instanceof DOMRect ? DOMRect : DOMRectReadOnly)(...rectof(v));
	if (v instanceof DOMMatrixReadOnly)
		return setmat(new (v instanceof DOMMatrix ? DOMMatrix : DOMMatrixReadOnly)(), matof(v).slice(), isflat(v));
	return v instanceof DOMQuad ? DOMQuad.fromQuad(v.toJSON()) : null;
}
