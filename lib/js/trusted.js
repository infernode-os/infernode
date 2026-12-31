// Trusted Types (the W3C standard): strings that a policy of the page's
// made, and the places a document may take no other string: its markup,
// scripts and scripts' addresses.  A page asks for it by its Content
// Security Policy: require-trusted-types-for 'script'.  Put into dom.js.

let TTNEEDED = 0;	// 1: said to a reader only (a policy that reports), 2: refused
let ttdefault = null;	// the default policy
const TTKINDS = {HTML: 'TrustedHTML', Script: 'TrustedScript', ScriptURL: 'TrustedScriptURL'};

function ttclass(name) {
	const C = {[name]: class {
		constructor(key, v) {
			if (key !== KEY)
				throw new TypeError('Illegal constructor');
			hidden(this, {_v: v});
		}
		toString() { return ttown(C, this)._v; }
		toJSON() { return ttown(C, this)._v; }
	}}[name];
	return C;
}
const ttis = (C, x) => isobj(x) && x instanceof C && Object.hasOwn(x, '_v');
const ttown = (C, x) => { if (!ttis(C, x)) throw nobrand(); return x; };
const TrustedHTML = ttclass('TrustedHTML'), TrustedScript = ttclass('TrustedScript'), TrustedScriptURL = ttclass('TrustedScriptURL');
const TTCLASS = {HTML: TrustedHTML, Script: TrustedScript, ScriptURL: TrustedScriptURL};

// what a parser is to do with markup, passed by a policy
class TrustedHTMLParserOptions {
	constructor(key, o) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_o: o});
	}
}
const ttopts = (x) => { if (!isobj(x) || !(x instanceof TrustedHTMLParserOptions) || !Object.hasOwn(x, '_o')) throw nobrand(); return x; };

class TrustedTypePolicy {
	constructor(key, name, rules) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_name: name, _rules: rules});
	}
	get name() { return ttpolicy(this)._name; }
	createHTML(input, ...args) { opneeds('createHTML', 'TrustedTypePolicy', 1, arguments.length); return ttmake(ttpolicy(this), 'HTML', input, args); }
	createScript(input, ...args) { opneeds('createScript', 'TrustedTypePolicy', 1, arguments.length); return ttmake(ttpolicy(this), 'Script', input, args); }
	createScriptURL(input, ...args) { opneeds('createScriptURL', 'TrustedTypePolicy', 1, arguments.length); return ttmake(ttpolicy(this), 'ScriptURL', input, args); }
	createParserOptions(options = undefined, ...args) {
		const f = ttpolicy(this)._rules.createParserOptions;
		if (!f)
			throw new TypeError(`Failed to execute 'createParserOptions' on 'TrustedTypePolicy': Policy ${this._name}'s TrustedTypePolicyOptions did not specify a 'createParserOptions' member.`);
		const o = ttoptions(f, parseroptions(options, false), args);
		if (o === null)
			throw new TypeError("The policy's createParserOptions did not return parser options.");
		return new TrustedHTMLParserOptions(KEY, o);
	}
}
const ttpolicy = (x) => { if (!isobj(x) || !(x instanceof TrustedTypePolicy) || !Object.hasOwn(x, '_rules')) throw nobrand(); return x; };
function ttmake(p, kind, input, args) {
	const f = p._rules['create' + kind];
	if (!f)
		throw new TypeError(`Failed to execute 'create${kind}' on 'TrustedTypePolicy': Policy ${p._name}'s TrustedTypePolicyOptions did not specify a 'create${kind}' member.`);
	const v = Reflect.apply(f, undefined, [str(input), ...args]);
	return new TTCLASS[kind](KEY, v === null || v === undefined ? '' : kind === 'ScriptURL' ? wellformed(v) : str(v));
}
// a policy's options: what its function gives for those asked for (which
// it is given a copy of); null if it gives none
function ttoptions(f, o, args) {
	const given = {runScripts: o.runScripts};
	if (o.sanitizer !== null)
		given.sanitizer = new Sanitizer(o.sanitizer instanceof Sanitizer ? o.sanitizer.get() : o.sanitizer);
	const v = Reflect.apply(f, undefined, [given, ...args]);
	return isobj(v) ? parseroptions(v, false) : null;
}

class TrustedTypePolicyFactory extends EventTarget {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super();
		hidden(this, {_empty: new TrustedHTML(KEY, ''), _none: new TrustedScript(KEY, ''), _names: new Set()});
	}
	createPolicy(name, options = undefined) {
		strictly(this, TrustedTypePolicyFactory);
		opneeds('createPolicy', 'TrustedTypePolicyFactory', 1, arguments.length);
		name = str(name);
		const o = dictof(options, 'The policy options'), rules = {};
		for (const k of ['createHTML', 'createParserOptions', 'createScript', 'createScriptURL']) {
			const f = o[k];
			if (f === undefined)
				continue;
			if (typeof f !== 'function')
				throw new TypeError(`Failed to execute 'createPolicy' on 'TrustedTypePolicyFactory': member ${k} is not a function.`);
			rules[k] = f;
		}
		if (!INWORKER)
			cspmetas();
		let no = false;
		for (const p of CSPS) {
			const l = p.d.get('trusted-types');
			if (l === undefined)
				continue;
			const dup = this._names.has(name) && !l.some((x) => lowascii(x) === "'allow-duplicates'");
			if (!dup && /^[-#=_/@.%A-Za-z0-9]+$/.test(name) && l.some((x) => x === '*' || x === name))
				continue;
			cspsay(p, 'trusted-types', 'trusted-types-policy', name.slice(0, 40));
			no = no || !p.report;
		}
		if (no)
			throw new TypeError(`Failed to execute 'createPolicy' on 'TrustedTypePolicyFactory': Policy "${name}" disallowed.`);
		if (name === 'default' && ttdefault)
			throw new TypeError(`Failed to execute 'createPolicy' on 'TrustedTypePolicyFactory': Policy with name "default" already exists.`);
		const p = new TrustedTypePolicy(KEY, name, rules);
		this._names.add(name);
		if (name === 'default')
			ttdefault = p;
		return p;
	}
	isHTML(v) { strictly(this, TrustedTypePolicyFactory); opneeds('isHTML', 'TrustedTypePolicyFactory', 1, arguments.length); return ttis(TrustedHTML, v); }
	isScript(v) { strictly(this, TrustedTypePolicyFactory); opneeds('isScript', 'TrustedTypePolicyFactory', 1, arguments.length); return ttis(TrustedScript, v); }
	isScriptURL(v) { strictly(this, TrustedTypePolicyFactory); opneeds('isScriptURL', 'TrustedTypePolicyFactory', 1, arguments.length); return ttis(TrustedScriptURL, v); }
	get emptyHTML() { strictly(this, TrustedTypePolicyFactory); return this._empty; }
	get emptyScript() { strictly(this, TrustedTypePolicyFactory); return this._none; }
	get defaultPolicy() { strictly(this, TrustedTypePolicyFactory); return ttdefault; }
	getAttributeType(tag, attr, ns = undefined, attrns = undefined) {
		strictly(this, TrustedTypePolicyFactory);
		opneeds('getAttributeType', 'TrustedTypePolicyFactory', 2, arguments.length);
		const of = nsof(ns) ?? HTMLNS, t = ttattrtype(of, lowascii(str(tag)), nsof(attrns), lowascii(str(attr)));
		return t && t[0];
	}
	getPropertyType(tag, prop, ns = undefined) {
		strictly(this, TrustedTypePolicyFactory);
		opneeds('getPropertyType', 'TrustedTypePolicyFactory', 2, arguments.length);
		tag = lowascii(str(tag));
		prop = str(prop);
		if ((nsof(ns) ?? HTMLNS) === HTMLNS) {
			if (tag === 'iframe' && prop === 'srcdoc')
				return 'TrustedHTML';
			if (tag === 'script' && (prop === 'innerText' || prop === 'src' || prop === 'text' || prop === 'textContent'))
				return prop === 'src' ? 'TrustedScriptURL' : 'TrustedScript';
		}
		return prop === 'innerHTML' || prop === 'outerHTML' ? 'TrustedHTML' : null;
	}
}
const trustedTypes = new TrustedTypePolicyFactory(KEY);

// [the kind an attribute takes, the sink's name], null if any string does
function ttattrtype(ns, tag, attrns, attr) {
	if (attrns === null && (ns === HTMLNS || ns === SVGNS || ns === MATHNS) && attr.startsWith('on') && ISHANDLER(attr.slice(2)))
		return ['TrustedScript', 'Element ' + attr];
	if (ns === HTMLNS && attrns === null) {
		if (tag === 'iframe' && attr === 'srcdoc')
			return ['TrustedHTML', 'HTMLIFrameElement srcdoc'];
		if (tag === 'script' && attr === 'src')
			return ['TrustedScriptURL', 'HTMLScriptElement src'];
	}
	if (ns === SVGNS && tag === 'script' && attr === 'href' && (attrns === null || attrns === XLINKNS))
		return ['TrustedScriptURL', 'SVGScriptElement href'];
	return null;
}
let handlernames = null;
const ISHANDLER = (t) => (handlernames ||= new Set(EVENTNAMES.concat(WINDOWEVENTS).map(lowascii))).has(t) && t !== 'domcontentloaded';

const TTDIRECTIVE = 'require-trusted-types-for', ttasks = (p) => p.d.has(TTDIRECTIVE) && p.d.get(TTDIRECTIVE).includes("'script'");
// (set as each policy comes: most pages have none, and are asked nothing)
function ttneeded() { TTNEEDED = CSPS.some((p) => ttasks(p) && !p.report) ? 2 : CSPS.some(ttasks) ? 1 : 0; }

for (const C of [TrustedHTML, TrustedScript, TrustedScriptURL, TrustedHTMLParserOptions, TrustedTypePolicy, TrustedTypePolicyFactory])
	defineProperty(C, 'length', {value: 0, configurable: true});

// a script element's text as a trusted sink, or a parser, last had it
const TTSCRIPT = new Map();

// v as the string a place takes that is to be given one of kind ('HTML',
// 'Script' or 'ScriptURL'); sink its name
function ttvet(kind, v, sink, el = null) {
	if (ttis(TTCLASS[kind], v))
		return v._v;
	v = str(v);
	return TTNEEDED ? ttpassed(kind, v, sink, el) : v;
}
function ttpassed(kind, v, sink, el) {
	const f = ttdefault && ttdefault._rules['create' + kind];
	if (f) {
		const r = Reflect.apply(f, undefined, [v, TTKINDS[kind], sink]);
		if (r !== null && r !== undefined)
			return str(r);
	}
	for (const p of CSPS)
		if (ttasks(p))
			cspsay(p, TTDIRECTIVE, 'trusted-types-sink', sink + '|' + (sink === 'Function' ? v.replace(/^(async )?function\*? anonymous/, '') : v).slice(0, 40), el);
	if (TTNEEDED < 2)
		return v;
	const [of, name] = sink.split(' ');
	throw new TypeError(`Failed to set the '${name}' property on '${of}': This document requires '${TTKINDS[kind]}' assignment. The action has been blocked.`);
}
// an attribute's value, as setAttribute is given it
function ttattr(i, name, ns, v) {
	const t = ttattrtype(N.ns(i) === 0 ? HTMLNS : N.ns(i) === 1 ? SVGNS : N.ns(i) === 2 ? MATHNS : '', N.name(i), ns, name);
	return t === null ? str(v) : ttvet(t[0].slice(7), v, t[1], wrap(i));
}
// markup for the sink given, where the default policy has a say in how it
// is parsed: a fragment; null if it has none
function ttparsed(html, sink, el, ctx, run = false) {
	if (!TTNEEDED || !ttdefault || !ttdefault._rules.createParserOptions || isxml(ctx))
		return null;
	const [text, o] = vetmarkup(html, {runScripts: run}, sink, el, false);
	return wrap(markupin(text, N.kind(ctx) === ELEMENT ? ctx : idof(el && el.host || el || document.body), sanitizerof(o.sanitizer, false), o.runScripts, true));
}
// code made from a string: whether the policies allow it
function cspeval(src, trusted, sink) {
	if (!trusted && TTNEEDED) {
		let v;
		try {
			v = ttpassed('Script', src, sink, null);
		} catch (x) { }
		if (v !== src)
			throw new EvalError("Evaluating a string as JavaScript violates this document's Trusted Types policy.");
	}
	if (evalblocked(src))
		throw new EvalError("Evaluating a string as JavaScript violates this document's Content Security Policy.");
	return src;
}
function evalblocked(src) {
	let no = false;
	const f = running();
	if (f && keptto(f))	// (a policy of its own is kept to by its running none: framerun.js)
		return true;
	for (const p of CSPS) {
		const l = p.d.get('script-src') ?? p.d.get('default-src');
		if (l === undefined || l.some((k) => (k = lowascii(k)) === "'unsafe-eval'" || k === "'trusted-types-eval'" && CSPS.some((q) => !q.report && ttasks(q))))
			continue;
		cspsay(p, 'script-src', 'eval', l.some((k) => lowascii(k) === "'report-sample'") ? src.slice(0, 40) : '');
		no = no || !p.report;
	}
	return no;
}
N.evalhook((op, x, y) => HOSTCODE ? undefined : op === 2 ? cspeval(x, y, 'Function') : ttis(TrustedScript, x) ? op === 1 ? x._v : cspeval(x._v, true) :
	op === 0 && typeof x === 'string' ? cspeval(x, false, 'eval') : undefined);

function ttwrite(op, parts) {
	const own = parts.length > 0 && parts.every((p) => ttis(TrustedHTML, p)), s = parts.map((p) => ttis(TrustedHTML, p) ? p._v : str(p)).join('');
	return own || !TTNEEDED ? s : ttpassed('HTML', s, 'Document ' + op, null);
}
// the properties that take one
for (const [C, k, kind, sink] of [[HTMLScriptElement, 'src', 'ScriptURL', 'HTMLScriptElement src'], [HTMLScriptElement, 'text', 'Script', 'HTMLScriptElement text'],
	[HTMLScriptElement, 'textContent', 'Script', 'HTMLScriptElement textContent'], [HTMLScriptElement, 'innerText', 'Script', 'HTMLScriptElement innerText'],
	[HTMLIFrameElement, 'srcdoc', 'HTML', 'HTMLIFrameElement srcdoc']]) {
	let d;
	for (let o = C.prototype; !d; o = Object.getPrototypeOf(o))
		d = Object.getOwnPropertyDescriptor(k === 'text' ? Node.prototype : o, k === 'text' ? 'textContent' : k);
	const o = {get [k]() { return k === 'text' ? scripttext(idof(this)) : Reflect.apply(d.get, this, []); }, set [k](v) { Reflect.apply(d.set, this, [v = ttvet(kind, k === 'textContent' && (v === null || v === undefined) || k === 'innerText' && v === null ? '' : v, sink, this)]);
		if (kind === 'Script')
			TTSCRIPT.set(idof(this), TTNEEDED ? scripttext(idof(this)) : v);
	}};
	defineProperty(C.prototype, k, {...Object.getOwnPropertyDescriptor(o, k), enumerable: true, configurable: true});
}
// (the policies the document came with)
if (!INWORKER) {
	const l = N.attr(1, '\0csp'), r = N.attr(1, '\0cspro');
	l !== null && cspadd(l, false);
	r !== null && cspadd(r, true);
	const e = N.attr(1, '\0reports');
	e !== null && reportends(e);
	hidenonces = l !== null || r !== null;	// (those it came with: page.b)
}
