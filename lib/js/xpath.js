// XPath 1.0, and DOM's interfaces to it (DOM 8).  An expression is made
// into closures of a context {n, at, size}: the node, its position and how
// many there are.  A node is its number, an attribute its AttrNode; a node
// set is an array of them in the document's order.

const XPNAME = '[A-Za-z_\\u00c0-\\u00d6\\u00d8-\\u00f6\\u00f8-\\u02ff\\u0370-\\u037d\\u037f-\\u1fff\\u200c\\u200d\\u2070-\\u218f\\u2c00-\\u2fef\\u3001-\\ud7ff\\ud800-\\udfff\\uf900-\\ufdcf\\ufdf0-\\ufffd]' +
	'[-.0-9A-Za-z_\\u00b7\\u00c0-\\u00d6\\u00d8-\\u00f6\\u00f8-\\u037d\\u037f-\\u1fff\\u200c\\u200d\\u203f\\u2040\\u2070-\\u218f\\u2c00-\\u2fef\\u3001-\\ud7ff\\ud800-\\udfff\\uf900-\\ufdcf\\ufdf0-\\ufffd]*';
const XPNUMBER = /\d+(?:\.\d*)?|\.\d+/y, XPWORD = new RegExp('(' + XPNAME + ')(?::(\\*|' + XPNAME + '))?(?!:(?!:))', 'y');
const XPAXES = {'child': 1, 'descendant': 1, 'parent': 1, 'ancestor': 1, 'following-sibling': 1, 'preceding-sibling': 1, 'following': 1,
	'preceding': 1, 'attribute': 1, 'namespace': 1, 'self': 1, 'descendant-or-self': 1, 'ancestor-or-self': 1};
const XPTYPES = {'node': 1, 'text': 1, 'comment': 1, 'processing-instruction': 1};
const xpbad = (s) => domerr('SyntaxError', "The string '" + s + "' is not a valid XPath expression.");

const XPBEFORE = new Set(['@', '::', '(', '[', ',', '$', '/', '//']);	// (an operand may follow)
const XPPUNCT = new Set(['..', '::', '//', '!=', '<=', '>=', '(', ')', '[', ']', '.', '@', ',', '/', '|', '+', '-', '=', '<', '>', '*', '$']);
const XPOPS = new Set(['|', '+', '-', '=', '<', '>', '!=', '<=', '>=']);
function xptokens(s) {
	const l = [], end = s.replace(/[ \t\r\n]+$/, '').length;	// [kind, text, local part]
	for (let k = 0;;) {
		let c = s[k];
		while (k < end && (c === ' ' || c === '\t' || c === '\r' || c === '\n'))
			c = s[++k];
		if (k >= end)
			return l;
		if (c === '"' || c === "'") {
			const e = s.indexOf(c, k + 1);
			if (e < 0)
				throw xpbad(s);
			l.push(['str', s.slice(k + 1, e)]);
			k = e + 1;
			continue;
		}
		if (c >= '0' && c <= '9' || c === '.' && s[k + 1] >= '0' && s[k + 1] <= '9') {
			XPNUMBER.lastIndex = k;
			const n = XPNUMBER.exec(s)[0];
			l.push(['num', +n]);
			k += n.length;
			continue;
		}
		// (what follows an operand is an operator: XPath 3.7)
		const last = l.length ? l[l.length - 1] : null, oper = last && !(last[0] === 'op' || last[0] === 'p' && XPBEFORE.has(last[1]));
		const two = c + s[k + 1], p = XPPUNCT.has(two) ? two : XPPUNCT.has(c) ? c : null;
		if (p !== null) {
			l.push(p === '*' ? oper ? ['op', p] : ['name', p, undefined] : [XPOPS.has(p) ? 'op' : 'p', p, undefined]);
			k += p.length;
			continue;
		}
		XPWORD.lastIndex = k;
		const m = XPWORD.exec(s);
		if (!m)
			throw xpbad(s);
		if (oper) {
			if (m[2] !== undefined || !['and', 'or', 'div', 'mod'].includes(m[1]))
				throw xpbad(s);
			l.push(['op', m[1]]);
		} else
			l.push(['name', m[1], m[2]]);
		k += m[0].length;
	}
}

// ---- values ----

const xpparent = (n) => typeof n === 'number' ? N.parent(n) : n._el;
function xproot(n) {
	let r = n;
	for (let p = xpparent(n); p; p = N.parent(p))
		r = p;
	return r;
}
function xporder(l) {	// a set of nodes in the document's order
	if (l.length < 2)
		return l;
	const of = (n) => typeof n === 'number' ? n : n._el, within = new Map();
	for (const n of l) {
		const e = of(n);
		within.has(e) ? within.get(e).push(n) : within.set(e, [n]);
	}
	const r = [];
	const put = (e) => {
		const g = within.get(e);
		if (!g)
			return;
		if (g.length > 1) {
			const ks = e ? attrkeys(e) : [];
			g.sort((a, b) => typeof a === 'number' ? -1 : typeof b === 'number' ? 1 : ks.indexOf(a._key) - ks.indexOf(b._key));
		}
		r.push(...g);
	};
	const es = [...within.keys()];
	if (es.length < 12) {
		es.sort((a, b) => a && b ? wrap(a).compareDocumentPosition(wrap(b)) & 4 ? -1 : 1 : a - b);
		es.forEach(put);
		return r;
	}
	put(0);
	let left = es.length - (within.has(0) ? 1 : 0);
	for (const root of new Set(es.filter((e) => e).map(xproot)))
		for (let n = root; n && left; n = xpnext(n, root))
			if (within.has(n)) {
				put(n);
				left--;
			}
	return r;
}
function xpover(n, top) {	// the node after n and what is in it, in top
	for (; n && n !== top; n = N.parent(n)) {
		const s = N.next(n);
		if (s)
			return s;
	}
	return 0;
}
const xpnext = (n, top) => N.first(n) || xpover(n, top);

function xptext(n) {	// a node's string-value
	if (typeof n !== 'number')
		return n.value;
	const k = N.kind(n);
	return k === TEXT || k === COMMENT ? N.data(n) : k === DOCTYPE ? '' : N.textof(n);
}
function xpstr(v) {
	if (typeof v === 'number') {
		const s = v === 0 ? '0' : String(v);
		if (s.indexOf('e') < 0)
			return s;
		if (Math.abs(v) >= 1)
			return BigInt(v).toString();
		const [m, e] = s.split('e-'), d = m.replace(/[-.]/g, '');
		return (v < 0 ? '-' : '') + '0.' + '0'.repeat(e - 1) + d;
	}
	return Array.isArray(v) ? v.length ? xptext(v[0]) : '' : String(v);
}
const xpnumber = (s) => /^[ \t\r\n]*-?(\d+(\.\d*)?|\.\d+)[ \t\r\n]*$/.test(s) ? parseFloat(s) : NaN;
const xpnum = (v) => typeof v === 'number' ? v : typeof v === 'boolean' ? +v : xpnumber(xpstr(v));
const xpbool = (v) => Array.isArray(v) ? v.length > 0 : !!v;	// (NaN is false)
function xpset(v) {
	if (!Array.isArray(v))
		throw domerr('SyntaxError', 'Type conversion failed while evaluating the expression.');
	return v;
}
function xpcompare(op, a, b) {
	const eq = op === '=' || op === '!=';
	const one = (x, y, num) => {
		if (num) {
			x = xpnum(x);
			y = xpnum(y);
		}
		return op === '=' ? x === y : op === '!=' ? x !== y : op === '<' ? x < y : op === '>' ? x > y : op === '<=' ? x <= y : x >= y;
	};
	const sa = Array.isArray(a), sb = Array.isArray(b);
	if (sa && sb) {
		const tb = b.map(xptext);
		return a.some((x) => { const t = xptext(x); return tb.some((y) => one(t, y, !eq)); });
	}
	if (sa || sb) {
		const o = sa ? b : a;
		if (typeof o === 'boolean')
			return one(xpbool(a), xpbool(b), !eq);
		const num = !eq || typeof o === 'number';
		return (sa ? a : b).some((x) => sa ? one(xptext(x), o, num) : one(o, xptext(x), num));
	}
	if (!eq || typeof a === 'number' && typeof b !== 'boolean' || typeof b === 'number' && typeof a !== 'boolean')
		return one(a, b, true);
	return typeof a === 'boolean' || typeof b === 'boolean' ? one(xpbool(a), xpbool(b)) : one(a, b);
}

// ---- functions: least and most arguments, what is given, what it does ----

const xpself = (c, a) => a.length ? a[0](c) : [c.n];
const xpwords = (s) => s.split(/[ \t\r\n]+/).filter((x) => x !== '');
function xpname(n, how) {
	if (n === undefined)
		return '';
	if (typeof n !== 'number')
		return how === 'uri' ? n._ns || '' : how === 'local' ? n._local : n.name;
	const k = N.kind(n);
	if (k === COMMENT && N.name(n).charCodeAt(0) === 63)
		return how === 'uri' ? '' : wrap(n).target;
	if (k !== ELEMENT)
		return '';
	const e = wrap(n);
	return how === 'uri' ? e.namespaceURI || '' : how === 'local' || e.prefix === null ? e.localName : e.prefix + ':' + e.localName;
}
const XPFUNCS = {
	last: [0, 0, 'n', (c) => c.size],
	position: [0, 0, 'n', (c) => c.at],
	count: [1, 1, 'n', (c, a) => xpset(a[0](c)).length],
	id: [1, 1, 's', (c, a) => {
		const v = a[0](c), l = new Set(xpwords(Array.isArray(v) ? v.map(xptext).join(' ') : xpstr(v))), r = [];
		let top = xproot(c.n);
		if (typeof top !== 'number' || N.kind(top) === ELEMENT)
			top = idof(typeof c.n === 'number' ? docof(c.n) : c.n.ownerDocument);
		for (let n = top; n && l.size; n = xpnext(n, top))
			if (N.kind(n) === ELEMENT && l.delete(N.attr(n, 'id')))
				r.push(n);
		return r;
	}],
	'local-name': [0, 1, 't', (c, a) => xpname(xpset(xpself(c, a))[0], 'local')],
	'namespace-uri': [0, 1, 't', (c, a) => xpname(xpset(xpself(c, a))[0], 'uri')],
	name: [0, 1, 't', (c, a) => xpname(xpset(xpself(c, a))[0], '')],
	string: [0, 1, 't', (c, a) => xpstr(xpself(c, a))],
	concat: [2, Infinity, 't', (c, a) => a.map((f) => xpstr(f(c))).join('')],
	'starts-with': [2, 2, 'b', (c, a) => xpstr(a[0](c)).startsWith(xpstr(a[1](c)))],
	contains: [2, 2, 'b', (c, a) => xpstr(a[0](c)).includes(xpstr(a[1](c)))],
	'substring-before': [2, 2, 't', (c, a) => { const s = xpstr(a[0](c)); return s.slice(0, Math.max(0, s.indexOf(xpstr(a[1](c))))); }],
	'substring-after': [2, 2, 't', (c, a) => { const s = xpstr(a[0](c)), t = xpstr(a[1](c)), k = s.indexOf(t); return k < 0 ? '' : s.slice(k + t.length); }],
	substring: [2, 3, 't', (c, a) => {
		const s = xpstr(a[0](c)), from = Math.round(xpnum(a[1](c))), to = a.length > 2 ? from + Math.round(xpnum(a[2](c))) : Infinity;
		return from !== from || to !== to ? '' : s.slice(Math.max(0, from - 1), Math.max(0, to - 1));
	}],
	'string-length': [0, 1, 'n', (c, a) => xpstr(xpself(c, a)).length],
	'normalize-space': [0, 1, 't', (c, a) => xpwords(xpstr(xpself(c, a))).join(' ')],
	translate: [3, 3, 't', (c, a) => {
		const from = xpstr(a[1](c)), to = xpstr(a[2](c));
		return xpstr(a[0](c)).replace(/[^]/g, (x) => { const k = from.indexOf(x); return k < 0 ? x : to.charAt(k); });
	}],
	boolean: [1, 1, 'b', (c, a) => xpbool(a[0](c))],
	not: [1, 1, 'b', (c, a) => !xpbool(a[0](c))],
	true: [0, 0, 'b', () => true],
	false: [0, 0, 'b', () => false],
	lang: [1, 1, 'b', (c, a) => {
		const want = lowascii(xpstr(a[0](c)));
		for (let e = typeof c.n === 'number' ? c.n : c.n._el; e; e = N.parent(e)) {
			const v = N.kind(e) === ELEMENT ? N.attr(e, 'xml:lang') : null;
			if (v !== null)
				return lowascii(v) === want || lowascii(v).startsWith(want + '-');
		}
		return false;
	}],
	number: [0, 1, 'n', (c, a) => xpnum(xpself(c, a))],
	sum: [1, 1, 'n', (c, a) => xpset(a[0](c)).reduce((s, n) => s + xpnumber(xptext(n)), 0)],
	floor: [1, 1, 'n', (c, a) => Math.floor(xpnum(a[0](c)))],
	ceiling: [1, 1, 'n', (c, a) => Math.ceil(xpnum(a[0](c)))],
	round: [1, 1, 'n', (c, a) => Math.round(xpnum(a[0](c)))],
};

// ---- steps ----

const XPREVERSE = {'parent': 1, 'ancestor': 1, 'ancestor-or-self': 1, 'preceding': 1, 'preceding-sibling': 1};
function xpaxis(axis, n) {	// the nodes of an axis, nearest first
	const r = [], a = typeof n !== 'number';
	switch (axis) {
	case 'self':
		return [n];
	case 'child':
		return a ? r : N.children(n, false);
	case 'descendant-or-self':
		r.push(n);
	case 'descendant':
		if (!a)
			for (let k = xpnext(n, n); k; k = xpnext(k, n))
				r.push(k);
		return r;
	case 'ancestor-or-self':
		r.push(n);
	case 'parent':
	case 'ancestor':
		for (let p = xpparent(n); p; p = N.parent(p)) {
			r.push(p);
			if (axis === 'parent')
				break;
		}
		return r;
	case 'following-sibling':
	case 'preceding-sibling':
		if (!a)
			for (let k = n; (k = axis === 'following-sibling' ? N.next(k) : N.prev(k)); )
				r.push(k);
		return r;
	case 'following':
		for (let k = a ? n._el && xpnext(n._el, 0) : xpover(n, 0); k; k = xpnext(k, 0))
			r.push(k);
		return r;
	case 'preceding':
		for (let p = a ? n._el : n; p; p = N.parent(p))
			for (let s = N.prev(p); s; s = N.prev(s)) {
				const l = [s];
				for (let k = xpnext(s, s); k; k = xpnext(k, s))
					l.push(k);
				r.push(...l.reverse());
			}
		return r;
	case 'attribute':
		if (!a && N.kind(n) === ELEMENT)
			for (const k of attrkeys(n)) {
				const x = attrnode(n, k);
				if (x._ns !== XMLNSNS)
					r.push(x);
			}
		return r;
	}
	return r;
}
const xphtml = (n) => N.ns(n) === 0 && !isxml(n);	// an HTML element of an HTML document
// what a name test takes: * or a name, in a namespace a prefix gave or none
function xpnametest(axis, name, ns) {
	const low = lowascii(name);
	if (axis === 'attribute')
		return (a) => name === '*' ? ns === null || a._ns === ns :
			ns === null && a._ns === null && xphtml(a._el) ? lowascii(a._local) === low : a._local === name && (a._ns || null) === ns;
	return (n) => {
		if (typeof n !== 'number' || N.kind(n) !== ELEMENT)
			return false;
		if (name === '*' && ns === null)
			return true;
		const html = xphtml(n);
		if (html && ns === null)
			return lowascii(N.name(n)) === low;
		const e = wrap(n);
		if ((e.namespaceURI || null) !== ns)
			return false;
		return name === '*' || (html ? lowascii(e.localName) === low : e.localName === name && (ns !== null || isxml(n)));
	};
}

// the operators, by how closely they bind: what each gives and does
// (made once: an expression passes through every level at each operand)
const xpcomparing = (ops) => Object.fromEntries(ops.map((o) => [o, ['b', (a, b, c) => xpcompare(o, a(c), b(c))]]));
const XPOR = {or: ['b', (a, b, c) => xpbool(a(c)) || xpbool(b(c))]}, XPAND = {and: ['b', (a, b, c) => xpbool(a(c)) && xpbool(b(c))]},
	XPEQUAL = xpcomparing(['=', '!=']), XPORDER = xpcomparing(['<', '>', '<=', '>=']),
	XPSUM = {'+': ['n', (a, b, c) => xpnum(a(c)) + xpnum(b(c))], '-': ['n', (a, b, c) => xpnum(a(c)) - xpnum(b(c))]},
	XPPRODUCT = {'*': ['n', (a, b, c) => xpnum(a(c)) * xpnum(b(c))], div: ['n', (a, b, c) => xpnum(a(c)) / xpnum(b(c))], mod: ['n', (a, b, c) => xpnum(a(c)) % xpnum(b(c))]},
	XPUNION = {'|': ['s', (a, b, c) => {
		const x = xpset(a(c)), y = xpset(b(c));
		return !x.length ? y : !y.length ? x : xporder([...new Set([...x, ...y])]);
	}]};

// The parser: each returns a closure, with what it gives in .gives ('n' a
// number, 't' text, 'b' true or false, 's' nodes, '' not known) and whether
// it asks where its context is in .where
class XPathMaker {
	constructor(s, ns) {
		hidden(this, {s, ns, l: xptokens(s), k: 0});
	}
	is(kind, text) { const t = this.l[this.k]; return !!t && t[0] === kind && t[1] === text; }
	take(kind, text) { return this.is(kind, text) && !!++this.k; }
	need(text) {
		if (!this.take('p', text))
			throw xpbad(this.s);
	}
	made(f, gives, parts) {
		f.gives = gives;
		f.where = parts.some((p) => p.where);
		return f;
	}
	all() {
		const f = this.or();
		if (this.k < this.l.length)
			throw xpbad(this.s);
		return f;
	}
	left(next, ops) {
		let a = next.call(this);
		for (;;) {
			const t = this.l[this.k];
			if (!t || t[0] !== 'op' || !ops[t[1]])
				return a;
			this.k++;
			const b = next.call(this), x = a, [gives, f] = ops[t[1]];
			a = this.made((c) => f(x, b, c), gives, [x, b]);
		}
	}
	or() { return this.left(this.and, XPOR); }
	and() { return this.left(this.equal, XPAND); }
	equal() { return this.left(this.order, XPEQUAL); }
	order() { return this.left(this.sum, XPORDER); }
	sum() { return this.left(this.product, XPSUM); }
	product() { return this.left(this.minus, XPPRODUCT); }
	minus() {
		let k = 0;
		while (this.take('op', '-'))
			k++;
		const a = this.union();
		return k ? this.made((c) => k % 2 ? -xpnum(a(c)) : xpnum(a(c)), 'n', [a]) : a;
	}
	union() { return this.left(this.path, XPUNION); }
	path() {
		const t = this.l[this.k];
		if (!t || t[0] === 'op')
			throw xpbad(this.s);
		let start = null;
		const n = this.l[this.k + 1], call = t[0] === 'name' && n && n[0] === 'p' && n[1] === '(' && !(t[1] in XPTYPES && t[2] === undefined);
		if (t[0] === 'num' || t[0] === 'str' || call || t[0] === 'p' && (t[1] === '(' || t[1] === '$')) {
			start = this.filter();
			if (!this.is('p', '/') && !this.is('p', '//'))
				return start;
			const from = start;
			start = this.made((c) => xpset(from(c)), 's', [from]);
		} else if (this.is('p', '/') || this.is('p', '//')) {
			start = this.made((c) => { const r = xproot(c.n); return typeof r === 'number' ? [r] : []; }, 's', []);
			if (this.take('p', '/')) {
				const m = this.l[this.k];
				if (!m || !(m[0] === 'name' || m[0] === 'p' && ['.', '..', '@'].includes(m[1])))
					return start;
				start = this.step(start);
			}
		} else
			start = this.step(this.made((c) => [c.n], 's', []));
		for (;;) {
			if (this.take('p', '/'))
				start = this.step(start);
			else if (this.take('p', '//'))
				start = this.step(start, true);
			else
				return start;
		}
	}
	predicates() {
		const l = [];
		while (this.take('p', '[')) {
			const f = this.or();
			this.need(']');
			l.push(f);
		}
		return l;
	}
	kept(l, preds) {	// those of l, in the order they are counted, the predicates keep
		for (const f of preds) {
			if (!l.length)
				break;
			const size = l.length;
			l = l.filter((n, k) => { const v = f({n, at: k + 1, size}); return typeof v === 'number' ? v === k + 1 : xpbool(v); });
		}
		return l;
	}
	uri(prefix) {
		const u = this.ns(prefix);
		if (u === null)
			throw domerr('NamespaceError', "The string '" + this.s + "' contains unresolvable namespaces.");
		return u === '' ? null : u;
	}
	step(from, deep) {	// deep: after //
		let axis = 'child', test = (n) => true, plain = null;
		if (this.take('p', '.'))
			axis = 'self';
		else if (this.take('p', '..'))
			axis = 'parent';
		else {
			let t = this.l[this.k];
			if (this.take('p', '@'))
				axis = 'attribute';
			else if (t && t[0] === 'name' && t[2] === undefined && this.l[this.k + 1] && this.l[this.k + 1][1] === '::' && this.l[this.k + 1][0] === 'p') {
				if (!Object.hasOwn(XPAXES, t[1]))
					throw xpbad(this.s);
				axis = t[1];
				this.k += 2;
			}
			t = this.l[this.k++];
			if (!t || t[0] !== 'name')
				throw xpbad(this.s);
			if (t[2] === undefined && this.take('p', '(')) {
				let want = null;
				if (!Object.hasOwn(XPTYPES, t[1]))
					throw xpbad(this.s);
				if (t[1] === 'processing-instruction' && this.l[this.k] && this.l[this.k][0] === 'str')
					want = this.l[this.k++][1];
				this.need(')');
				const pi = (n) => N.name(n).charCodeAt(0) === 63;
				if (t[1] === 'text')
					test = (n) => typeof n === 'number' && N.kind(n) === TEXT;
				else if (t[1] !== 'node')
					test = (n) => typeof n === 'number' && N.kind(n) === COMMENT && (t[1] === 'comment' ? !pi(n) : pi(n) && (want === null || wrap(n).target === want));
			} else {
				const ns = t[2] === undefined ? null : this.uri(t[1]);
				plain = t[2] ?? t[1];
				test = xpnametest(axis, plain, ns);
				if (t[2] !== undefined)
					plain = null;
			}
		}
		const preds = this.predicates();
		// //x is /descendant-or-self::node()/child::x, and so descendant::x when no predicate counts
		if (deep && axis === 'child' && preds.every((f) => 'tbs'.includes(f.gives || '-') && !f.where))
			axis = 'descendant';
		else if (deep) {
			const f = from;
			from = this.made((c) => this.walk(f(c), 'descendant-or-self', () => true, []), 's', [f]);
		}
		const f = this.made((c) => this.walk(from(c), axis, test, preds, axis === 'descendant' ? plain : null), 's', [from]);
		return f;
	}
	walk(l, axis, test, preds, name) {
		const back = axis in XPREVERSE;
		const of = (n) => {
			const all = name && name !== '*' && typeof n === 'number' ? N.descendants(n, 'name', name) : xpaxis(axis, n);
			const r = this.kept(all.filter(test), preds);
			return back ? r.reverse() : r;
		};
		if (l.length === 1)
			return of(l[0]);
		const r = new Set();
		let ordered = true, last = 0;
		if (axis === 'descendant' || axis === 'descendant-or-self') {	// what is in one already walked is there already
			if (!preds.some((f) => f.where || !'tbs'.includes(f.gives || '-')))
				l = l.filter((n) => typeof n !== 'number' || !(last && wrap(last).contains(wrap(n))) && (last = n));
			else
				ordered = false;
		} else
			ordered = axis === 'self' || axis === 'attribute';
		for (const n of l)
			for (const x of of(n))
				r.add(x);
		return ordered ? [...r] : xporder([...r]);
	}
	filter() {
		const t = this.l[this.k++];
		let f;
		if (t[0] === 'num' || t[0] === 'str')
			f = this.made(() => t[1], t[0] === 'num' ? 'n' : 't', []);
		else if (t[1] === '$' && t[0] === 'p') {	// (a variable: a page has no way to give one a value)
			const v = this.l[this.k++];
			if (!v || v[0] !== 'name' || v[1] === '*' || v[2] === '*')
				throw xpbad(this.s);
			if (v[2] !== undefined)
				this.uri(v[1]);
			f = this.made(() => '', 't', []);
		} else if (t[0] === 'p') {
			f = this.or();
			this.need(')');
		} else {
			const d = t[2] === undefined && Object.hasOwn(XPFUNCS, t[1]) ? XPFUNCS[t[1]] : null, args = [];
			if (t[2] !== undefined)
				this.uri(t[1]);
			this.k++;
			if (!this.take('p', ')')) {
				do
					args.push(this.or());
				while (this.take('p', ','));
				this.need(')');
			}
			if (!d || args.length < d[0] || args.length > d[1])
				throw xpbad(this.s);
			f = this.made((c) => d[3](c, args), d[2], args);
			if (t[1] === 'last' || t[1] === 'position')
				f.where = true;
		}
		const preds = this.predicates();
		return preds.length ? this.made((c) => this.kept(xpset(f(c)), preds), 's', [f]) : f;
	}
}

// ---- DOM's interfaces ----

function xpexpr(what, s, resolver) {
	s = str(s);
	if (resolver !== undefined && resolver !== null && typeof resolver !== 'object' && typeof resolver !== 'function')
		throw new TypeError("Failed to execute '" + what + "' on 'XPathEvaluator': parameter " + "is not an object.");
	const ns = (prefix) => {
		if (prefix === 'xml')
			return XMLNS;
		if (!resolver)
			return null;
		try {	// (a callback interface: what it throws is the page's error, and no answer)
			let u;
			if (typeof resolver === 'function')
				u = resolver.call(undefined, prefix);
			else {
				const f = resolver.lookupNamespaceURI;
				if (typeof f !== 'function')
					throw new TypeError("XPathNSResolver's 'lookupNamespaceURI' property is not callable.");
				u = f.call(resolver, prefix);
			}
			return u === undefined || u === null ? null : str(u);
		} catch (x) {
			report(x);
			return null;
		}
	};
	return new XPathMaker(s, ns).all();
}
function xpresult(what, f, node, type, result) {
	if (!isnode(node) && !(node instanceof AttrNode))
		throw new TypeError("Failed to execute 'evaluate' on '" + what + "': parameter 'contextNode' is not of type 'Node'.");
	if (result !== undefined && result !== null && !(result instanceof XPathResult))
		throw new TypeError("Failed to execute 'evaluate' on '" + what + "': the result is not of type 'XPathResult'.");
	type = type === undefined ? 0 : +type & 0xffff;
	const attr = node instanceof AttrNode;
	if (!attr && N.kind(idof(node)) === DOCTYPE)
		throw domerr('NotSupportedError', "The node provided is '" + node.nodeName + "', which is not a valid context node type.");
	const v = f({n: attr ? node : idof(node), at: 1, size: 1}), set = Array.isArray(v);
	if (type === 0)
		type = set ? 4 : typeof v === 'number' ? 1 : typeof v === 'string' ? 2 : 3;
	if (type > 3 && type < 10 && !set)
		throw new TypeError('The result is not a node set, and therefore cannot be converted to the desired type.');
	return new XPathResult(KEY, type, type === 1 ? xpnum(v) : type === 2 ? xpstr(v) : type === 3 ? xpbool(v) : set ? v : []);
}
class XPathResult {
	#type; #v; #at = 0; #gen;
	constructor(key, type, v) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		this.#type = type;
		this.#v = v;
		this.#gen = byattrs();
	}
	#as(what, ok, why) {
		if (!ok)
			throw new TypeError("Failed to read the '" + what + "' property from 'XPathResult': The result type is not " + why + '.');
		return this.#v;
	}
	#node(k) { const n = this.#v[k]; return n === undefined ? null : typeof n === 'number' ? wrap(n) : n; }
	get resultType() { return this.#type; }
	get numberValue() { return this.#as('numberValue', this.#type === 1, 'a number'); }
	get stringValue() { return this.#as('stringValue', this.#type === 2, 'a string'); }
	get booleanValue() { return this.#as('booleanValue', this.#type === 3, 'a boolean'); }
	get singleNodeValue() { this.#as('singleNodeValue', this.#type === 8 || this.#type === 9, 'a single node'); return this.#node(0); }
	get invalidIteratorState() { return (this.#type === 4 || this.#type === 5) && this.#gen !== byattrs(); }
	get snapshotLength() { return this.#as('snapshotLength', this.#type === 6 || this.#type === 7, 'a snapshot').length; }
	iterateNext() {
		this.#as('iterateNext', this.#type === 4 || this.#type === 5, 'an iterator');
		if (this.invalidIteratorState)
			throw domerr('InvalidStateError', 'The document has mutated since the result was returned.');
		return this.#at < this.#v.length ? this.#node(this.#at++) : null;
	}
	snapshotItem(k) {
		if (!arguments.length)
			throw new TypeError("Failed to execute 'snapshotItem' on 'XPathResult': 1 argument required, but only 0 present.");
		this.#as('snapshotItem', this.#type === 6 || this.#type === 7, 'a snapshot');
		return this.#node(k >>> 0);
	}
}
['ANY_TYPE', 'NUMBER_TYPE', 'STRING_TYPE', 'BOOLEAN_TYPE', 'UNORDERED_NODE_ITERATOR_TYPE', 'ORDERED_NODE_ITERATOR_TYPE',
	'UNORDERED_NODE_SNAPSHOT_TYPE', 'ORDERED_NODE_SNAPSHOT_TYPE', 'ANY_UNORDERED_NODE_TYPE', 'FIRST_ORDERED_NODE_TYPE'].forEach((nm, k) => {
	for (const o of [XPathResult, XPathResult.prototype])
		defineProperty(o, nm, {value: k, enumerable: true});
});
class XPathExpression {
	#f;
	constructor(key, f) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		this.#f = f;
	}
	evaluate(node, type = 0, result = null) { return xpresult('XPathExpression', this.#f, node, type, result); }
}
class XPathEvaluator {
	createExpression(s, resolver = null) {
		if (!arguments.length)
			throw new TypeError("Failed to execute 'createExpression' on 'XPathEvaluator': 1 argument required, but only 0 present.");
		return new XPathExpression(KEY, xpexpr('createExpression', s, resolver));
	}
	createNSResolver(node) {
		if (!isnode(node) && !(node instanceof AttrNode))
			throw new TypeError("Failed to execute 'createNSResolver' on 'XPathEvaluator': parameter 1 is not of type 'Node'.");
		return node;
	}
	evaluate(s, node, resolver = null, type = 0, result = null) {
		if (arguments.length < 2)
			throw new TypeError("Failed to execute 'evaluate' on 'XPathEvaluator': 2 arguments required, but only " + arguments.length + ' present.');
		if (!isnode(node) && !(node instanceof AttrNode))
			throw new TypeError("Failed to execute 'evaluate' on 'XPathEvaluator': parameter 2 is not of type 'Node'.");
		return xpresult('XPathEvaluator', xpexpr('evaluate', s, resolver), node, type, result);
	}
}
for (const k of ['createExpression', 'createNSResolver', 'evaluate'])
	defineProperty(Document.prototype, k, {value: XPathEvaluator.prototype[k], writable: true, enumerable: true, configurable: true});
strictops(Document, {createExpression: 1, createNSResolver: 1, evaluate: 2, createTreeWalker: 1, createNodeIterator: 1}, '', ['createExpression', 'createNSResolver', 'evaluate', 'createTreeWalker', 'createNodeIterator']);
strictops(XPathEvaluator, {createExpression: 1, createNSResolver: 1, evaluate: 2});
