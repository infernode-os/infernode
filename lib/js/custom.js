// Custom elements (HTML 4.13): registries, the page's and those a script
// makes for a tree of its own; how an element becomes a class of the
// page's; and what it is told, when the change that it is told of is done.

const CUSTOM = new Map(), CUSTOMBYCTOR = new Map();	// the page's registry: definitions by name, by class
const CESCOPED = new Map();	// a class -> the definition a script's own registry has of it
let ceextends = false;	// some definition is of an element HTML has (a customized built-in)
const CEIS = new Map();	// an element -> its is value, null: none, whatever its attribute says now
const CEFAILED = new Set();	// elements whose constructor threw
const CEREG = new Map();	// an element, shadow root or document -> its registry, or null, where that is not the page's
const CENAMES = new Set('annotation-xml color-profile font-face font-face-src font-face-uri font-face-format font-face-name missing-glyph'.split(' '));
const cename = (s) => /^[a-z][^\0\t\n\f\r \/>A-Z]*$/.test(s) && s.includes('-') && !CENAMES.has(s);
const ceconstructs = (f) => {	// (asked without a property of f's looked at)
	try { new (new Proxy(f, {construct() { return {}; }}))(); return true; } catch (x) { return false; }
};

class CustomElementRegistry {
	constructor(key, at) {	// (at: the frame's document it is the registry of)
		const own = key === KEY, page = own && !at;
		hidden(this, {_names: page ? CUSTOM : new Map(), _ctors: page ? CUSTOMBYCTOR : new Map(), _when: new Map(), _defining: false, _scoped: !own, _roots: new Set(), _at: own ? at || 1 : 0});
	}
	define(name, ctor, options) {
		if (arguments.length < 2)
			throw new TypeError("Failed to execute 'define' on 'CustomElementRegistry': 2 arguments required, but only " + arguments.length + ' present.');
		name = str(name);
		if (typeof ctor !== 'function')
			throw new TypeError("Failed to execute 'define' on 'CustomElementRegistry': parameter 2 is not of type 'Function'.");
		let of = options === undefined || options === null ? undefined : options.extends;
		of = of === undefined ? undefined : str(of);
		const cannot = (why) => domerr('NotSupportedError', "Failed to execute 'define' on 'CustomElementRegistry': " + why);
		if (!ceconstructs(ctor))
			throw new TypeError("Failed to execute 'define' on 'CustomElementRegistry': parameter 2 is not a constructor.");
		if (!cename(name))
			throw domerr('SyntaxError', "Failed to execute 'define' on 'CustomElementRegistry': '" + name + "' is not a valid custom element name");
		if (this._names.has(name))
			throw cannot("the name '" + name + "' has already been used with this registry");
		if (this._ctors.has(ctor))
			throw cannot('this constructor has already been used with this registry');
		if (of !== undefined) {
			if (this._scoped)
				throw cannot('a registry of a script\'s own has no customized built-in elements');
			if (cename(of) || !Object.hasOwn(HTMLCLASSES, of) && !KNOWNTAGS.has(of))
				throw cannot("'" + of + "' is not an element of HTML's");
		}
		if (this._defining)
			throw cannot('this registry is defining an element');
		this._defining = true;
		const def = {name, local: of ?? name, ctor, reg: this, observed: [], calls: {}, face: false, nointernals: false, noshadow: false};
		try {
			const proto = ctor.prototype;
			if (typeof proto !== 'object' && typeof proto !== 'function' || proto === null)
				throw new TypeError("Failed to execute 'define' on 'CustomElementRegistry': constructor prototype is not an object");
			const call = (k) => {
				const f = proto[k];
				if (f !== undefined && typeof f !== 'function')
					throw new TypeError(`Failed to execute 'define' on 'CustomElementRegistry': '${k}' is not a function.`);
				def.calls[k] = f;
			};
			['connectedCallback', 'disconnectedCallback', 'connectedMoveCallback', 'adoptedCallback', 'attributeChangedCallback'].forEach(call);
			const strings = (l) => {
				if (l === undefined)
					return [];
				if (typeof l !== 'object' && typeof l !== 'function' || l === null || typeof l[Symbol.iterator] !== 'function')
					throw new TypeError("Failed to execute 'define' on 'CustomElementRegistry': The object must have a callable @@iterator property.");
				return Array.from(l, str);
			};
			if (def.calls.attributeChangedCallback)
				def.observed = strings(ctor.observedAttributes);
			const without = strings(ctor.disabledFeatures);
			def.nointernals = without.includes('internals');
			def.noshadow = without.includes('shadow');
			def.face = !!ctor.formAssociated;
			if (def.face)
				['formAssociatedCallback', 'formResetCallback', 'formDisabledCallback', 'formStateRestoreCallback'].forEach(call);
		} finally {
			this._defining = false;
		}
		this._names.set(name, def);
		this._ctors.set(ctor, def);
		if (this._at !== 1)
			CESCOPED.set(ctor, def);
		if (of !== undefined)
			ceextends = true;
		ceops++;
		try {
			for (const root of this._at ? this._at === 1 || FRAMEDOCS.has(this._at) ? [this._at] : [] :	// (nothing in a document its window has no more)
					 new Set([1, ...FRAMEDOCS.keys(), ...this._roots]))
				for (const e of cewithin(root, def.local))
					if (cedef(e) === def)
						ceupgrade(e, def);
		} finally {
			cedone();
		}
		const w = this._when.get(name);
		if (w) {
			this._when.delete(name);
			w.resolve(ctor);
		}
	}
	get(name) { return this._names.get(str(name))?.ctor; }
	getName(ctor) {
		if (typeof ctor !== 'function')
			throw new TypeError("Failed to execute 'getName' on 'CustomElementRegistry': parameter 1 is not of type 'Function'.");
		return this._ctors.get(ctor)?.name ?? null;
	}
	whenDefined(name) {
		try {
			strictly(this, CustomElementRegistry);
			opneeds('whenDefined', 'CustomElementRegistry', 1, arguments.length);
			name = str(name);
			if (!cename(name))
				throw domerr('SyntaxError', "Failed to execute 'whenDefined' on 'CustomElementRegistry': Invalid element name: '" + name + "'");
		} catch (x) {
			return Promise.reject(x);
		}
		const d = this._names.get(name);
		if (d)
			return Promise.resolve(d.ctor);
		let w = this._when.get(name);
		if (!w) {
			w = {};
			w.promise = new Promise((r) => { w.resolve = r; });
			this._when.set(name, w);
		}
		return w.promise;
	}
	upgrade(root) {
		ceops++;
		try {
			for (const e of cewithin(nodeid(root), '*')) {
				const d = cedef(e);
				if (d && d.reg === this)
					ceupgrade(e, d);
			}
		} finally {
			cedone();
		}
	}
	initialize(root) {	// what has no registry in root has this one
		const r = nodeid(root), doc = isdoc(root) ? root : docof(r);
		if (!this._scoped && (isdoc(root) || idof(doc) !== this._at))
			throw domerr('NotSupportedError', "Failed to execute 'initialize' on 'CustomElementRegistry': the page's registry is for the page's document.");
		if ((isdoc(root) || root instanceof ShadowRoot) && cereg(r) === null)
			ceset(r, this);
		ceops++;
		try {
			for (const e of [r, ...N.descendants(r, 'name', '*')])
				if (N.kind(e) === ELEMENT && cereg(e) === null) {
					ceset(e, this);
					const d = cedef(e);
					if (d)
						ceupgrade(e, d);
				}
		} finally {
			cedone();
		}
	}
}

// ---- which registry, which definition ----

let ceglobal = null;	// the page's registry, once it is made
function ceset(i, r) {	// r a registry or null
	if (r && r._at && r._at === docofid(i) && r._at !== i)	// (absent: whatever its document's is)
		CEREG.delete(i);
	else
		CEREG.set(i, r);
	if (r && r._scoped && N.kind(i) !== ELEMENT)
		r._roots.add(i);
}
const docofid = (i) => otherdocs ? idof(docof(i)) : 1;
function cereg(i) {
	if (CEREG.size) {
		const r = CEREG.get(i);
		if (r !== undefined)
			return r;
	}
	if (otherdocs === 0 || i === 1)
		return ceglobal;
	const d = docofid(i);
	return ceof(d);
}
// the registry of document d; a frame's page has one of its own, made when it is first asked for
function ceof(d) {
	if (d === 1)
		return ceglobal;
	const r = CEREG.get(d);
	if (r !== undefined || !FRAMEDOCS.has(d))
		return r ?? null;
	const own = new CustomElementRegistry(KEY, d);
	CEREG.set(d, own);
	return own;
}
// what is given as customElementRegistry: undefined, null or a registry
function cegiven(options, what) {
	const r = options === null || typeof options !== 'object' ? undefined : options.customElementRegistry;
	if (r !== undefined && r !== null && !(r instanceof CustomElementRegistry))
		throw new TypeError(`Failed to execute '${what}': member customElementRegistry is not of type 'CustomElementRegistry'.`);
	return r;
}
function ceis(i) {	// its is value
	const v = CEIS.get(i);
	return v !== undefined ? v : N.attr(i, 'is');
}
function cedef(i) {	// the definition for element i, null if there is none
	if (N.ns(i) !== 0)
		return null;
	const nm = N.name(i), dash = nm.indexOf('-') > 0;
	if (!dash && !ceextends)
		return null;
	const r = cereg(i);
	if (!r)
		return null;
	if (dash) {
		const d = r._names.get(nm);
		return d && d.local === nm ? d : null;
	}
	const is = ceis(i), d = is === null ? undefined : r._names.get(is);
	return d && d.local === nm ? d : null;
}
const cestate = (i) => CEDEFS.get(i);	// the definition element i has been made by
const CEDEFS = new Map();
function cewithin(root, name) {	// the elements of a name in a tree, and in the shadow trees in it
	const l = N.kind(root) === ELEMENT && (name === '*' || N.name(root) === name) ? [root] : [];
	l.push(...N.descendants(root, 'name', name));
	let parts = 0;
	if (SHADOWS.length)
		for (const sr of SHADOWS.slice())
			if (root === 1 ? connected(idof(sr)) : seeninside(root, idof(sr))) {
				const in0 = N.descendants(idof(sr), 'name', name);
				if (in0.length)
					(l.push(...in0), parts++);
			}
	return parts ? inorder(l) : l;
}
// nodes in shadow-including tree order (DOM 4.8): what is in a host's
// shadow tree after the host and before its children
function inorder(l) {
	const paths = new Map();
	for (const i of l) {
		const p = [W[i] || wrap(i)];
		for (let r; (r = W[treeroot(idof(p[0]))]) instanceof ShadowRoot; )
			p.unshift(r._host);
		paths.set(i, p);
	}
	return l.sort((a, b) => {
		const x = paths.get(a), y = paths.get(b);
		let k = 0;
		while (k < x.length && k < y.length && x[k] === y[k])
			k++;
		if (k === x.length || k === y.length)
			return x.length - y.length;
		return x[k].compareDocumentPosition(y[k]) & 4 ? -1 : 1;
	});
}

// ---- reactions ----

let ceops = 0;	// changes under way: what they are to tell is told when the outermost is done
let CEQUEUE = [];	// the elements with something to be told
const CETELL = new Map();	// element -> what it is to be told, in order
function cequeue(i, f) {
	const l = CETELL.get(i);
	if (l)
		l.push(f);
	else
		CETELL.set(i, [f]);
	CEQUEUE.push(i);
	if (ceops === 0)
		ceflush();
}
function cedone() {
	if (--ceops === 0 && CEQUEUE.length)
		ceflush();
}
function ceflush() {
	const q = CEQUEUE, n = ceops;
	CEQUEUE = [];
	ceops = 0;	// (what a callback changes is told of within it)
	for (const i of q) {
		const l = CETELL.get(i);
		if (!l)
			continue;
		while (l.length)
			l.shift()();
		if (CETELL.get(i) === l)
			CETELL.delete(i);
	}
	ceops = n;
}
function cecall(i, name, args) {	// element i is to be told of something
	const d = CEDEFS.get(i), f = d && d.calls[name];
	if (!f && !(name === 'connectedMoveCallback' && d))
		return;
	cequeue(i, () => {
		const say = (g, a) => { if (g) try { g.apply(W[i], a); } catch (x) { report(x); } };
		if (f)
			say(f, args);
		else {	// (one with no word for a move is taken out and put in)
			say(d.calls.disconnectedCallback, []);
			say(d.calls.connectedCallback, []);
		}
	});
}
function ceattr(i, name, old, v, ns) {
	const d = CEDEFS.get(i);
	if (d && d.observed.includes(name))
		cecall(i, 'attributeChangedCallback', [name, old, v, ns]);
}

// ---- making one ----

// The document whose parser is making a custom element, or telling it of
// the attributes it was made with: it is not opened, written or closed
// meanwhile (HTML 8.4's throw-on-dynamic-markup-insertion counter)
let MARKUPSHUT = null, ceparsing = null;	// (ceparsing: one a script has written, whose elements are now made)
function markupshut(d, f) {
	const was = MARKUPSHUT;
	MARKUPSHUT = d ?? was;
	try { return f(); } finally { MARKUPSHUT = was; }
}
function markupopen(d, what) {
	if (d._xml)
		throw domerr('InvalidStateError', `Failed to execute '${what}' on 'Document': Only HTML documents support ${what}().`);
	if (MARKUPSHUT === d)
		throw domerr('InvalidStateError', `Failed to execute '${what}' on 'Document': Custom Element constructor should not use ${what}().`);
}
// the document whose parser is thought of as having come to element i only now
function ceparser(i, ahead) {
	if (ahead)
		return document;
	const n = framedoc(i), d = n ? W[n] : null, r = n ? FRAMEDOCS.get(n) : null;
	if (d && r.starting && d._at && wrap(d._at).compareDocumentPosition(W[i]) & 4)
		return d;
	return ceparsing;
}
const CEMAKING = [];	// {def, i}: the elements whose constructors are running, i 0 once it has been had
function ceupgrade(i, def) {	// element i is to be def's
	if (CEDEFS.has(i) || CEFAILED.has(i))
		return;
	wrap(i, true);
	cequeue(i, () => ceupgradenow(i, def));
}
function ceupgradenow(i, def) {
	if (CEDEFS.has(i) || CEFAILED.has(i))
		return;
	const w = W[i], ahead = yettocome(i), was = lastparsed;
	CEFAILED.add(i);
	if (ahead)	// (as when the parser comes to it: what is before it is there)
		lastparsed = i;
	CEDEFS.set(i, def);
	const more = [], parser = ceparser(i, ahead);
	for (const k of attrkeys(i)) {
		const [ns, , local] = keyparts(i, k);
		if (k.charCodeAt(0) !== 0 || ns)
			ceattr1(more, i, def, local, attrof(i, k), ns, parser);
	}
	CEDEFS.delete(i);
	const made = {def, i, el: i};
	CEMAKING.push(made);
	try {
		if (def.noshadow && w._shadowroot instanceof ShadowRoot)
			throw domerr('NotSupportedError', 'The element has a shadow tree, which its definition disables.');
		const o = markupshut(parser, () => Reflect.construct(def.ctor, []));
		if (o !== w)
			throw new TypeError('The custom element constructor did not produce the element being upgraded.');
	} catch (x) {	// (it keeps the class it was given: only its definition is gone)
		report(x);
		return;
	} finally {
		CEMAKING.pop();
		lastparsed = was;
	}
	if (ahead)	// (the parser gives it them once it is made: HTML 13.2.6.1, create an element for a token)
		for (const k of attrkeys(i)) {
			const [ns, , local] = keyparts(i, k);
			if (k.charCodeAt(0) !== 0 || ns)
				mutated(i, 'attributes', {name: local, ns: ns || null, old: null});
		}
	CEFAILED.delete(i);
	CEDEFS.set(i, def);
	N.setattr(i, '\0defined', def.face ? 'face' : '');	// (:defined; :enabled or :disabled if it is a form's)
	// (what it is told first comes before what has been waiting)
	const l = CETELL.get(i), first = more;
	if (ceindoc(i) && !CONNECTED.has(i)) {
		CONNECTED.add(i);
		if (def.calls.connectedCallback)
			first.push(() => { try { def.calls.connectedCallback.call(W[i]); } catch (x) { report(x); } });
	}
	if (def.face)
		first.push(() => ceform(i));
	l.unshift(...first);
}
function ceattr1(l, i, def, name, v, ns, parser) {
	const f = def.calls.attributeChangedCallback;
	if (f && def.observed.includes(name))
		l.push(() => { try { markupshut(parser, () => f.call(W[i], name, null, v, ns)); } catch (x) { report(x); } });
}
// in a document, the page's or another
const ceindoc = (i) => connected(i) || otherdocs !== 0 && isdoc(wrap(i).getRootNode({composed: true}));

// what a class's constructor gives: the element being made, or a new one
function ceconstruct(target) {
	const top = CEMAKING.length ? CEMAKING[CEMAKING.length - 1] : null;
	const def = top && top.def.ctor === target ? top.def : CUSTOMBYCTOR.get(target) || CESCOPED.get(target);
	if (!def || builtin(target))
		throw new TypeError('Illegal constructor');
	// (the class of HTML's it is made from is the one for the element it is of)
	let C = target;
	while (C && !builtin(C))
		C = Object.getPrototypeOf(C);
	if (!C)	// (a function that calls HTML's constructor with itself as the new target)
		C = HTMLCLASSES[def.local] || HTMLElement;
	else if (C !== (def.local === def.name ? HTMLElement : HTMLCLASSES[def.local] || HTMLElement))
		throw new TypeError('Illegal constructor');
	let proto = target.prototype;
	if (typeof proto !== 'object' && typeof proto !== 'function' || proto === null)
		proto = C.prototype;
	if (top && top.def === def) {
		if (!top.i)
			throw new TypeError('This instance is already constructed');
		const w = W[top.i];
		top.i = 0;
		Object.setPrototypeOf(w, proto);
		return [w, 0];
	}
	const i = N.create(ELEMENT, def.local, 0);
	if (def.local !== def.name)
		CEIS.set(i, def.name);
	if (def.reg._scoped)
		CEREG.set(i, def.reg);
	else if (def.reg._at !== 1)
		ownedby(i, W[def.reg._at]);
	CEDEFS.set(i, def);
	N.setattr(i, '\0defined', def.face ? 'face' : '');
	return [proto, i];
}
let BUILTINS = null;	// HTML's own classes
const builtin = (C) => (BUILTINS ||= new Set([...Object.values(HTMLCLASSES), HTMLElement, HTMLUnknownElement])).has(C);

// a new HTML element of doc's (DOM 4.9, create an element), a custom one
// by its constructor, now
function htmlelement(doc, name, options) {
	let is = null, reg;
	if (typeof options === 'object' && options !== null) {
		reg = cegiven(options, 'createElement');
		if (options.is !== undefined)
			is = str(options.is);
		if (reg !== undefined && is !== null)
			throw domerr('NotSupportedError', "Failed to execute 'createElement' on 'Document': an element is given a registry or an is value, not both.");
		if (reg && reg._at && reg._at !== idof(doc))
			throw domerr('NotSupportedError', "Failed to execute 'createElement' on 'Document': the page's registry is for the page's document.");
	}
	if (reg === undefined)
		reg = cereg(idof(doc));
	const nm = is === null || reg && reg._names.get(name)?.local === name ? name : is, d = reg && nm.indexOf('-') > 0 ? reg._names.get(nm) : undefined;
	const own = d && d.local === name && d.name === name;
	if (own) {
		ceops++;
		let w = null;
		try {
			w = Reflect.construct(d.ctor, []);
			if (!(w instanceof HTMLElement))
				throw new TypeError('The custom element constructor did not produce an element of HTML.');
			const i = idof(w), bad = N.attrs(i).length ? 'must not have attributes' : N.first(i) ? 'must not have children' : N.parent(i) ? 'must not have a parent' :
				docof(i) !== document && docof(i) !== doc ? 'must be in the same document' : N.name(i) !== name ? 'must have the name it is made for' : '';
			if (bad)
				throw domerr('NotSupportedError', "Failed to execute 'createElement' on 'Document': The result " + bad);
			if (doc !== document)
				ownedby(i, doc);
		} catch (x) {
			report(x);
			const i = N.create(ELEMENT, name, 0);
			CEFAILED.add(i);
			w = W[i] = new HTMLUnknownElement(KEY, i);
			ownedby(i, doc);
			ceset(i, reg);
		} finally {
			cedone();
		}
		return w;
	}
	const i = N.create(ELEMENT, name, 0);
	keptis(i, is);
	if (!reg || reg._at !== idof(doc))
		CEREG.set(i, reg);
	const w = wrap(ownedby(i, doc), true);
	if (is === null)
		CEIS.delete(i);
	else if (d && d.local === name)
		ceupgradenowed(i, d);
	return w;
}
function ceupgradenowed(i, d) { ceops++; try { ceupgrade(i, d); } finally { cedone(); } }

// ---- in, out and to another document ----

const CONNECTED = new Set();	// those told they are connected, till they are taken out
function cein(i) {	// element i has come into a document
	if (CEDEFS.has(i)) {
		if (!CONNECTED.has(i)) {
			CONNECTED.add(i);
			cecall(i, 'connectedCallback', []);
			CEDEFS.get(i).face && cequeue(i, () => ceform(i));
		}
		return;
	}
	const d = cedef(i);
	if (d)
		ceupgrade(i, d);
}
function ceout(i) {
	if (CONNECTED.delete(i)) {
		cecall(i, 'disconnectedCallback', []);
		CEDEFS.get(i).face && cequeue(i, () => ceform(i));
	}
}
function ceadopted(n, from, to) {	// n and what is in it are to's now
	if (from === to)
		return;
	if (ADOPTED.size)	// (CSSOM 6.1.1: a shadow tree's constructed sheets were the other document's)
		for (const e of cewithin(n, '*')) {
			const sr = W[e] && W[e]._shadowroot;
			if (sr && (ADOPTED.get(idof(sr)) || []).length)
				adoptedset(idof(sr), []);
		}
	const eff = ceof(idof(to)), global = !!eff && !!eff._at;
	if (CEREG.size)
		for (const e of cewithin(n, '*'))	// (one with no registry has the document's: DOM's "adopt")
			for (const i of W[e] && W[e]._shadowroot ? [e, idof(W[e]._shadowroot)] : [e]) {
				const had = CEREG.get(i);
				if (had === undefined ? !global : had && had._at)	// (one document's own is the next one's own)
					global ? CEREG.delete(i) : CEREG.set(i, null);
				else if (had === null && global && !(i !== e && W[i]._nullkept)) {
					// (what is in something has what that is of, if that is the document's; what came by itself, the document's)
					const p = i === e && e !== n ? N.parent(e) : 0, up = p ? CEREG.get(p) : undefined;
					if (up === undefined || up && up._at)
						CEREG.delete(i);
				}
			}
	if (!CEDEFS.size)
		return;
	for (const e of cewithin(n, '*')) {
		cecall(e, 'adoptedCallback', [from, to]);
	}
}

// ---- those of a form (4.10.18.3): their form, and whether they are disabled ----

const CEFORMS = new Map();	// element -> [its form, whether it is disabled] as it was last told
function ceform(i) {
	const d = CEDEFS.get(i);
	if (!d || !d.face)
		return;
	const [f0, off0] = CEFORMS.get(i) || [0, false], f = formowner(i), off = W[i].matches(':disabled');
	CEFORMS.set(i, [f, off]);
	if (f !== f0)
		cecall(i, 'formAssociatedCallback', [wrap(f)]);
	if (off !== off0)
		cecall(i, 'formDisabledCallback', [off]);
}
function ceforms() {	// something that may change either has changed
	if (CEFORMS.size)
		for (const i of [...CEFORMS.keys()])
			ceform(i);
}
function ceins(nodes) {	// they have come into another document than the page's
	ceops++;
	try {
		for (const n of nodes)
			for (const e of cewithin(n, '*'))
				cein(e);
	} finally {
		cedone();
	}
}
function ceouts(n) {
	if (!CONNECTED.size)
		return;
	ceops++;
	try {
		for (const e of cewithin(n, '*'))
			ceout(e);
	} finally {
		cedone();
	}
}
// n is a copy: what is in it is made as an element is, with to's registry
// where it is another document's, and reg where it would have none
function cemade(n, to, reg) {
	ceops++;
	try {
		for (const e of cewithin(n, '*')) {
			if (to || reg !== undefined) {
				const was = CEREG.has(e) ? CEREG.get(e) : to === document && !reg ? ceglobal : null;
				const now = was && was._scoped ? was : reg !== undefined ? (was === null || !CEREG.has(e) ? reg : was) : ceof(docofid(e))?._at ? ceof(docofid(e)) : null;
				ceset(e, now);
			}
			const d = cedef(e);
			if (d)
				ceupgrade(e, d);
		}
	} finally {
		cedone();
	}
}
