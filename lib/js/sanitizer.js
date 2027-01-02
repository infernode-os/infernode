// Markup put into the page by its scripts (HTML 8.5, "dynamic markup
// insertion"): setHTML() and its like, which put in only what a sanitizer
// lets by, their unsafe ones, those that take it from a stream, and the
// Sanitizer itself.  Put into dom.js, after partial.js.

// ---- what a sanitizer lets by ----

const SANNS = {h: HTMLNS, s: SVGNS, m: MATHNS};
const SANDEFAULT = {	// the built-in safe default: elements with their own attributes, and the attributes of all
	m: 'a:href,hreflang,type math merror mfrac mi mmultiscripts mn mo:fence,form,largeop,lspace,maxsize,minsize,movablelimits,rspace,separator,stretchy,symmetric ' +
		'mover:accent mpadded:depth,height,lspace,voffset,width mphantom mprescripts mroot mrow ms mspace:depth,height,width msqrt mstyle msub msubsup msup mtable ' +
		'mtd:columnspan,rowspan mtext mtr munder:accentunder munderover:accent,accentunder semantics',
	h: 'a:href,hreflang,type abbr address article aside b bdi bdo blockquote:cite body br caption cite code col:span colgroup:span data:value dd del:cite,datetime dfn div dl dt ' +
		'em figcaption figure footer h1 h2 h3 h4 h5 h6 head header hgroup hr html i ins:cite,datetime kbd li:value main mark menu nav ol:reversed,start,type p pre q rp rt ruby ' +
		's samp search section small span strong sub sup table tbody td:colspan,headers,rowspan tfoot th:abbr,colspan,headers,rowspan,scope thead time:datetime title tr u ul var wbr',
	s: 'a:href,hreflang,type circle:cx,cy,pathLength,r defs desc ellipse:cx,cy,pathLength,rx,ry foreignObject:height,width,x,y g line:pathLength,x1,x2,y1,y2 ' +
		'marker:markerHeight,markerUnits,markerWidth,orient,preserveAspectRatio,refX,refY,viewBox metadata path:d,pathLength polygon:pathLength,points polyline:pathLength,points ' +
		'rect:height,pathLength,rx,ry,width,x,y svg:height,preserveAspectRatio,viewBox,width,x,y text:dx,dy,lengthAdjust,rotate,textLength,x,y ' +
		'textPath:lengthAdjust,method,path,side,spacing,startOffset,textLength title tspan:dx,dy,lengthAdjust,rotate,textLength,x,y',
	all: 'alignment-baseline baseline-shift clip-path clip-rule color color-interpolation cursor dir direction display displaystyle dominant-baseline fill fill-opacity fill-rule ' +
		'font-family font-size font-size-adjust font-stretch font-style font-variant font-weight lang letter-spacing marker-end marker-mid marker-start mathbackground mathcolor ' +
		'mathsize opacity paint-order pointer-events scriptlevel shape-rendering stop-color stop-opacity stroke stroke-dasharray stroke-dashoffset stroke-linecap stroke-linejoin ' +
		'stroke-miterlimit stroke-opacity stroke-width text-anchor text-decoration text-overflow text-rendering title transform transform-origin unicode-bidi vector-effect ' +
		'visibility white-space word-spacing writing-mode',
};
const SANUNSAFE = [['script', SVGNS], ['use', SVGNS], ...['base', 'embed', 'frame', 'iframe', 'object', 'script'].map((n) => [n, HTMLNS])];
// attributes that go somewhere: a javascript: address in one is a script
const SANGOES = new Set(['a href', 'area href', 'base href', 'button formaction', 'form action', 'input formaction', 'iframe src'].map((s) => HTMLNS + ' ' + s).concat(SVGNS + ' a href'));
const SANMOVES = new Set(['animate', 'animateTransform', 'set']);

// A configuration here has each list as a Map, by namespace and name (a
// processing instruction's by its target): of elements {name, namespace,
// attributes, removeAttributes}, those two Maps again or undefined.
const sankey = (o) => (o.namespace === null ? '' : o.namespace) + ' ' + o.name;
const sanbad = (why) => new TypeError('Invalid Sanitizer configuration: ' + why);
function sanname(v, ns) {	// canonical
	if (!isobj(v))
		return {name: str(v), namespace: ns};
	const name = v.name, n = v.namespace;
	if (name === undefined)
		throw new TypeError("The dictionary's member 'name' is required.");
	return {name: str(name), namespace: n === undefined ? ns : n === null || str(n) === '' ? null : str(n)};
}
function sanlist(v, each, dup = true) {
	if (!isobj(v) || typeof v[Symbol.iterator] !== 'function')
		throw new TypeError('The provided value cannot be converted to a sequence.');
	const m = new Map();
	for (const x of {[Symbol.iterator]: () => Reflect.apply(v[Symbol.iterator], v, [])}) {
		const o = each(x), k = o.target !== undefined ? o.target : sankey(o);
		if (m.has(k) && dup)
			throw sanbad(`"${o.target ?? o.name}" is there twice.`);
		m.set(k, o);
	}
	return m;
}
const sanattr = (v) => sanname(v, null);
const sanplain = (v) => sanname(v, HTMLNS);
function sanelement(v, dup = true) {
	const o = sanname(v, HTMLNS);
	if (isobj(v)) {
		const a = v.attributes, r = v.removeAttributes;
		if (a !== undefined)
			o.attributes = sanlist(a, sanattr, dup);
		if (r !== undefined)
			o.removeAttributes = sanlist(r, sanattr, dup);
	}
	if (!o.attributes && !o.removeAttributes)
		o.removeAttributes = new Map();
	return o;
}
function santarget(v) {
	if (!isobj(v))
		return {target: str(v)};
	if (v.target === undefined)
		throw new TypeError("The dictionary's member 'target' is required.");
	return {target: str(v.target)};
}
const isdataattr = (a) => a.namespace === null && a.name.startsWith('data-');
const meets = (a, b) => { if (a && b) for (const k of a.keys()) if (b.has(k)) return true; return false; };
const NOTREPLACED = [HTMLNS + ' html', SVGNS + ' svg', MATHNS + ' math'];

function sanconfig(v, open) {	// a page's dictionary; open: what it does not say is let by
	v = dictof(v, 'The sanitizer configuration');
	const c = {}, bools = {};
	for (const [k, each] of [['attributes', sanattr], ['comments'], ['dataAttributes'], ['elements', sanelement], ['javascriptURLs'], ['processingInstructions', santarget],
		['removeAttributes', sanattr], ['removeElements', sanplain], ['removeProcessingInstructions', santarget], ['replaceWithChildrenElements', sanplain]]) {
		const x = v[k];
		if (x !== undefined)
			c[k] = each ? sanlist(x, each) : !!x;
	}
	for (const [a, b] of [['elements', 'removeElements'], ['processingInstructions', 'removeProcessingInstructions'], ['attributes', 'removeAttributes']])
		if (c[a] && c[b])
			throw sanbad(`both ${a} and ${b} are given.`);
	c.elements || (c.removeElements ||= new Map());
	c.attributes || (c.removeAttributes ||= new Map());
	c.processingInstructions || c.removeProcessingInstructions || (c[open ? 'removeProcessingInstructions' : 'processingInstructions'] = new Map());
	c.comments ??= open;
	c.javascriptURLs ??= open;
	if (c.attributes)
		c.dataAttributes ??= open;
	else if (c.dataAttributes !== undefined)
		throw sanbad('dataAttributes is given with removeAttributes.');
	const re = c.replaceWithChildrenElements;
	if (re) {
		if (NOTREPLACED.some((k) => re.has(k)))
			throw sanbad('an element that cannot be replaced by its children.');
		if (meets(re, c.elements) || meets(re, c.removeElements))
			throw sanbad('an element is in two lists.');
	}
	const all = c.attributes;
	if (all && c.dataAttributes && [...all.values()].some(isdataattr))
		throw sanbad('a data attribute is given with dataAttributes.');
	for (const e of c.elements ? c.elements.values() : [])
		if (all) {
			if (meets(e.attributes, all) || e.removeAttributes && [...e.removeAttributes.keys()].some((k) => !all.has(k)) ||
				c.dataAttributes && e.attributes && [...e.attributes.values()].some(isdataattr))
				throw sanbad(`the attributes of "${e.name}".`);
		} else if (e.attributes && e.removeAttributes || meets(e.attributes, c.removeAttributes) || meets(e.removeAttributes, c.removeAttributes))
			throw sanbad(`the attributes of "${e.name}".`);
	return c;
}
function sandefault() {
	const c = {elements: new Map(), attributes: new Map(), comments: false, dataAttributes: false, javascriptURLs: false, processingInstructions: new Map()};
	const names = (s, m = new Map()) => { for (const n of s ? s.split(',') : []) m.set(' ' + n, {name: n, namespace: null}); return m; };
	for (const k of 'mhs')
		for (const e of SANDEFAULT[k].split(' ')) {
			const [name, a] = e.split(':'), o = {name, namespace: SANNS[k], attributes: names(a)};
			c.elements.set(sankey(o), o);
		}
	names(SANDEFAULT.all.replace(/ /g, ','), c.attributes);
	return c;
}
const sansame = (a, b) => (a ? a.size : -1) === (b ? b.size : -1) && (!a || [...a.keys()].every((k) => b.has(k)));

class Sanitizer {
	constructor(configuration = 'default') {
		if (configuration !== null && !isobj(configuration) && str(configuration) !== 'default')
			throw new TypeError(`Failed to construct 'Sanitizer': The provided value '${configuration}' is not a valid enum value of type SanitizerPresets.`);
		hidden(this, {_c: configuration === null || isobj(configuration) ? sanconfig(configuration, true) : sandefault()});
	}
	get() {
		const c = sanof(this), r = {};
		const bykey = (a, b) => a.namespace === b.namespace ? a.name < b.name ? -1 : a.name > b.name ? 1 : 0 : a.namespace === null ? -1 : b.namespace === null ? 1 : a.namespace < b.namespace ? -1 : 1;
		const names = (m) => [...m.values()].map((o) => ({name: o.name, namespace: o.namespace})).sort(bykey);
		if (c.elements)
			r.elements = [...c.elements.values()].sort(bykey).map((e) => {
				const o = {name: e.name, namespace: e.namespace};
				if (e.attributes)
					o.attributes = names(e.attributes);
				if (e.removeAttributes)
					o.removeAttributes = names(e.removeAttributes);
				return o;
			});
		for (const k of ['removeElements', 'replaceWithChildrenElements', 'attributes', 'removeAttributes'])
			if (c[k])
				r[k] = names(c[k]);
		for (const k of ['processingInstructions', 'removeProcessingInstructions'])
			if (c[k])
				r[k] = [...c[k].keys()].sort().map((target) => ({target}));
		for (const k of ['comments', 'dataAttributes', 'javascriptURLs'])
			if (c[k] !== undefined)
				r[k] = c[k];
		return r;
	}
	allowElement(element) {
		const c = sanof(this);
		opneeds('allowElement', 'Sanitizer', 1, arguments.length);
		const e = sanelement(element, false), k = sankey(e);
		const less = (m, not) => { for (const x of m.keys()) if (not(x)) m.delete(x); };
		if (!c.elements) {
			if (e.attributes || e.removeAttributes && e.removeAttributes.size)
				return false;
			const was = !!c.replaceWithChildrenElements && c.replaceWithChildrenElements.delete(k);
			return c.removeElements.delete(k) || was;
		}
		const was = !!c.replaceWithChildrenElements && c.replaceWithChildrenElements.delete(k);
		if (c.attributes) {
			if (e.attributes)
				less(e.attributes, (x) => c.attributes.has(x) || c.dataAttributes && isdataattr(e.attributes.get(x)));
			if (e.removeAttributes)
				less(e.removeAttributes, (x) => !c.attributes.has(x));
		} else {
			if (e.attributes) {
				less(e.attributes, (x) => e.removeAttributes && e.removeAttributes.has(x) || c.removeAttributes.has(x));
				delete e.removeAttributes;
			}
			if (e.removeAttributes)
				less(e.removeAttributes, (x) => c.removeAttributes.has(x));
		}
		const old = c.elements.get(k);
		if (old && sansame(old.attributes, e.attributes) && sansame(old.removeAttributes, e.removeAttributes))
			return was;
		c.elements.set(k, e);
		return true;
	}
	removeElement(element) {
		const c = sanof(this);
		opneeds('removeElement', 'Sanitizer', 1, arguments.length);
		return sanremove(c, sanplain(element));
	}
	replaceElementWithChildren(element) {
		const c = sanof(this);
		opneeds('replaceElementWithChildren', 'Sanitizer', 1, arguments.length);
		const e = sanplain(element), k = sankey(e);
		if (NOTREPLACED.includes(k) || c.replaceWithChildrenElements && c.replaceWithChildrenElements.has(k))
			return false;
		(c.elements || c.removeElements).delete(k);
		(c.replaceWithChildrenElements ||= new Map()).set(k, e);
		return true;
	}
	allowProcessingInstruction(pi) { return sanpi(sanof(this), 'allowProcessingInstruction', arguments, true); }
	removeProcessingInstruction(pi) { return sanpi(sanof(this), 'removeProcessingInstruction', arguments, false); }
	allowAttribute(attribute) {
		const c = sanof(this);
		opneeds('allowAttribute', 'Sanitizer', 1, arguments.length);
		const a = sanattr(attribute), k = sankey(a);
		if (!c.attributes)
			return c.removeAttributes.delete(k);
		if (c.dataAttributes && isdataattr(a) || c.attributes.has(k))
			return false;
		for (const e of c.elements ? c.elements.values() : [])
			e.attributes && e.attributes.delete(k);
		c.attributes.set(k, a);
		return true;
	}
	removeAttribute(attribute) {
		const c = sanof(this);
		opneeds('removeAttribute', 'Sanitizer', 1, arguments.length);
		return sanunattr(c, sanattr(attribute));
	}
	setComments(allow) {
		const c = sanof(this);
		opneeds('setComments', 'Sanitizer', 1, arguments.length);
		const was = c.comments;
		return was !== (c.comments = !!allow);
	}
	setDataAttributes(allow) {
		const c = sanof(this);
		opneeds('setDataAttributes', 'Sanitizer', 1, arguments.length);
		allow = !!allow;
		if (!c.attributes || c.dataAttributes === allow)
			return false;
		if (allow)
			for (const m of [c.attributes, ...[...(c.elements ? c.elements.values() : [])].map((e) => e.attributes)])
				for (const [k, a] of m || [])
					isdataattr(a) && m.delete(k);
		c.dataAttributes = allow;
		return true;
	}
	setJavascriptURLs(allow) {
		const c = sanof(this);
		opneeds('setJavascriptURLs', 'Sanitizer', 1, arguments.length);
		const was = c.javascriptURLs;
		return was !== (c.javascriptURLs = !!allow);
	}
	removeUnsafe() { return sansafe(sanof(this)); }
}
const sanof = (o) => { if (!isobj(o) || !(o instanceof Sanitizer) || !Object.hasOwn(o, '_c')) throw nobrand(); return o._c; };
function sanremove(c, e) {
	const k = sankey(e), was = !!c.replaceWithChildrenElements && c.replaceWithChildrenElements.delete(k);
	if (c.elements)
		return c.elements.delete(k) || was;
	if (c.removeElements.has(k))
		return was;
	c.removeElements.set(k, e);
	return true;
}
function sanpi(c, op, args, allow) {
	opneeds(op, 'Sanitizer', 1, args.length);
	const p = santarget(args[0]), m = c.processingInstructions || c.removeProcessingInstructions;
	if (!!c.processingInstructions !== allow)
		return m.delete(p.target);
	if (m.has(p.target))
		return false;
	m.set(p.target, p);
	return true;
}
function sanunattr(c, a) {
	const k = sankey(a);
	let did = false;
	if (!c.attributes && c.removeAttributes.has(k))
		return false;
	if (c.attributes)
		did = c.attributes.delete(k);
	for (const e of c.elements ? c.elements.values() : []) {
		if (e.attributes && e.attributes.delete(k))
			did = true;
		e.removeAttributes && e.removeAttributes.delete(k);
	}
	if (!c.attributes) {
		c.removeAttributes.set(k, a);
		did = true;
	}
	return did;
}
let sanhandlers = null;
function sansafe(c) {	// what could run a script taken out of it
	let did = false;
	for (const [name, namespace] of SANUNSAFE)
		did = sanremove(c, {name, namespace}) || did;
	sanhandlers ||= [...new Set(EVENTNAMES.concat(WINDOWEVENTS).map((t) => 'on' + lowascii(t)))].filter((n) => n !== 'ondomcontentloaded');
	for (const name of sanhandlers)
		did = sanunattr(c, {name, namespace: null}) || did;
	did = c.javascriptURLs || did;
	c.javascriptURLs = false;
	return did;
}
function sancopy(c) {
	const m = (x) => x && new Map(x), r = {...c};
	for (const k in r)
		if (r[k] instanceof Map)
			r[k] = m(r[k]);
	if (r.elements)
		for (const [k, e] of r.elements)
			r.elements.set(k, {...e, attributes: m(e.attributes), removeAttributes: m(e.removeAttributes)});
	return r;
}

// the nodes under top, sanitized.  They are the parser's own: no script
// has seen them, and nothing is told
const SANPLAIN = new Set();	// templates whose shadow root is not to be made: their parent was replaced
const isscripturl = (v) => { const u = parseurl(v, null); return !!u && u.protocol === 'javascript:'; };
function santree(top, c) {
	for (let n = N.first(top), next; n; n = next) {
		next = N.next(n);
		const kind = N.kind(n);
		if (kind === COMMENT) {
			const name = N.name(n);
			if (name.charCodeAt(0) !== 63 ? !c.comments : c.processingInstructions ? !c.processingInstructions.has(name.slice(1)) : c.removeProcessingInstructions.has(name.slice(1)))
				N.remove(n);
			continue;
		}
		if (kind !== ELEMENT)
			continue;
		const ns = N.ns(n) === 0 ? HTMLNS : N.ns(n) === 1 ? SVGNS : N.ns(n) === 2 ? MATHNS : null, name = N.name(n), k = (ns ?? '') + ' ' + name;
		if (c.replaceWithChildrenElements && c.replaceWithChildrenElements.has(k)) {
			const kids = N.children(n, false);
			for (const x of kids) {
				if (N.kind(x) === ELEMENT && N.name(x) === 'template' && N.ns(x) === 0)
					SANPLAIN.add(x);
				N.remove(x);
				N.insert(top, x, n);
			}
			if (name === 'template' && ns === HTMLNS)	// (what it holds is not its children)
				next = N.next(n);
			N.remove(n);
			next = kids.length ? kids[0] : next;
			continue;
		}
		const e = c.elements && c.elements.get(k);
		if (c.elements ? !e : c.removeElements.has(k)) {
			N.remove(n);
			continue;
		}
		const a = N.attrs(n);
		for (let j = 0; j < a.length; j += 2) {
			const [ans, , local] = keyparts(n, a[j]), ak = (ans ?? '') + ' ' + local;
			if (a[j].charCodeAt(0) === 0 && !a[j].startsWith('\0ns'))
				continue;
			const own = e && e.attributes && e.attributes.has(ak);
			let out = e && e.removeAttributes && e.removeAttributes.has(ak);
			if (c.attributes)
				out ||= !c.attributes.has(ak) && !own && !(c.dataAttributes && ans === null && local.startsWith('data-'));
			else
				out ||= c.removeAttributes.has(ak) || e && e.attributes && !own;
			if (!out && !c.javascriptURLs)
				out = (SANGOES.has(k + ' ' + local) && (ans === null || ans === XLINKNS && ns === SVGNS) || ns === MATHNS && local === 'href' && (ans === null || ans === XLINKNS)) && isscripturl(a[j + 1]) ||
					ns === SVGNS && SANMOVES.has(name) && ans === null && local === 'attributeName' && /^([^:]*:)?href$/.test(a[j + 1]);
			if (out)
				N.delattr(n, a[j]);
		}
		santree(templateholder(n), c);
	}
	for (let n = N.first(top), next; n; n = next) {	// (text the parser would have had in one)
		next = N.next(n);
		if (next && N.kind(n) === TEXT && N.kind(next) === TEXT) {
			N.setdata(n, N.data(n) + N.data(next));
			N.remove(next);
			next = n;
		}
	}
}

// ---- the options ----

// a method's options: {sanitizer: a configuration of its own, a preset or
// null, runScripts}
function parseroptions(o, safe) {
	o = dictof(o, 'The options');
	const run = o.runScripts, s = o.sanitizer;
	if (s !== undefined && !(isobj(s) || s === null) && str(s) !== 'default')
		throw new TypeError(`Failed to read the 'sanitizer' property: The provided value '${str(s)}' is not a valid enum value of type SanitizerPresets.`);
	return {sanitizer: s === undefined ? null : s === null ? {} : isobj(s) ? s : 'default', runScripts: !safe && !!run};
}
// the configuration to sanitize by; null: none
function sanitizerof(s, safe) {
	if (s === null) {
		if (!safe)
			return null;
		s = 'default';
	}
	let c;
	if (s === 'default')
		c = sandefault();
	else if (s instanceof Sanitizer)
		c = sancopy(sanof(s));
	else
		c = sanconfig(s, !safe);
	if (safe)
		sansafe(c);
	return c;
}

// markup and options as Trusted Types lets them by: [markup, options]
function vetmarkup(html, options, sink, el, safe, streamed = false) {
	if (safe)
		return [streamed ? '' : str(html), parseroptions(options, true)];
	const passed = isobj(options) && options instanceof TrustedHTMLParserOptions;
	let o = passed ? ttopts(options)._o : parseroptions(options, false);
	const own = ttis(TrustedHTML, html), s = streamed ? '' : own ? html._v : str(html);
	if (!TTNEEDED || passed)
		return [s, o];
	const f = ttdefault && ttdefault._rules.createParserOptions, vetted = f ? ttoptions(f, o, ['TrustedHTMLParserOptions', sink]) : null;
	if (vetted)
		return [s, vetted];
	// (options that could let more by than markup alone are to be vetted)
	const plain = (!o.runScripts || sink === 'Document parseHTMLUnsafe' || sink === 'Range createContextualFragment') && (o.sanitizer === null || isobj(o.sanitizer) && !(o.sanitizer instanceof Sanitizer) && !Reflect.ownKeys(o.sanitizer).length);
	if (f || streamed || !plain) {
		for (const p of CSPS)
			if (ttasks(p))
				cspsay(p, TTDIRECTIVE, 'trusted-types-sink', sink + '|', el);
		if (TTNEEDED === 2)
			throw new TypeError(`Failed to execute '${sink.split(' ')[1]}' on '${sink.split(' ')[0]}': This document requires 'TrustedHTMLParserOptions'.`);
	}
	return [own || streamed ? s : ttpassed('HTML', s, sink, el), o];
}

// ---- putting it in ----

const isscript = (i) => N.kind(i) === ELEMENT && N.name(i) === 'script' && N.ns(i) < 2;
// markup, parsed for a place in ctx and sanitized: in a fragment (its number)
function markupin(text, ctx, c, run, plain, root = 0) {	// (root: the shadow root it goes in, whose registry it is of)
		// plain: a <template> makes no shadow tree
	const f = N.create(DOCUMENT, '', 0);
	let l;
	ASHTML = true;
	try {
		l = fragparse(text, ctx);
	} finally {
		ASHTML = false;
	}
	for (const n of l)
		N.insert(f, n, 0);
	if (root && cereg(root) !== cereg(ctx))
		for (const e of N.descendants(f, 'name', '*'))
			CEREG.set(e, cereg(root));
	if (c)
		santree(f, c);
	if (run)
		for (const x of select(f, 'script', true))
			STARTED.delete(x);
	if (!plain)
		declareshadows(f);
	SANPLAIN.clear();
	return f;
}
// where markup beside node i goes: its parent, and what the parser is to
// take it for a part of
function besideof(i, op) {
	const p = N.parent(i), no = (why) => domerr('HierarchyRequestError', `Failed to execute '${op}': ${why}`);
	if (N.kind(p) === ELEMENT) {
		if (N.name(p) === 'html' && N.ns(p) === 0)
			throw no("the parent is the html element.");
		return [p, p];
	}
	const w = wrap(p), host = w instanceof ShadowRoot ? w.host : TEMPLATEOF.get(p) ? wrap(TEMPLATEOF.get(p)) : null;
	if (!host)
		throw no('the parent is not an element.');
	return [p, idof(host)];
}

// one stream of markup: what has come of it is parsed again from its
// start with each part, and what is there made to be that
class MarkupStream {
	constructor(ctx, c, run, place) {
		this.ctx = ctx;
		this.c = c;
		this.run = run;
		this.place = place;	// ([parent, before]): where it goes on
		this.doc = framedoc(place()[0]);
		this.text = '';
		this.top = [];
		this.held = false;
		this.defer = [];	// its scripts that wait for its end
		this.led = null;	// [text, what it said]: one there before, which what comes goes on
		this.done = 0;	// so much of text is there, to the end of a script
		this.waits = 0;	// the script it waits for
		this.ended = null;	// what is told when it ends, once it is to
		this.over = false;
		this.busy = false;	// going on after a script, when what its own scripts write waits its turn
		this.failed = () => {};
	}
	write(s) {
		this.text += s;
		this.held ||= /<template\s[^>]*\bfor\s*=/i.test(this.text);
		if (this.busy)
			return;
		if (this.waits)
			return this.placed(...this.place());
		if (!this.held)
			this.go();
	}
	// what has come put there, a script at a time: no more of it while one
	// that the parser waits for (HTML 4.12.1.1) has not run
	go() {
		const end = /<\/script\s*>/gi;
		while (this.run && !this.over) {
			end.lastIndex = this.done;
			const s = this.whole(), m = end.exec(s);
			if (m === null)
				break;
			this.done = end.lastIndex;
			this.show(s.slice(0, this.done));
			if (this.waits)
				return;
		}
		for (let n = -1; !this.over && n !== this.text.length; ) {
			n = this.text.length;
			this.show(this.whole());
		}
	}
	goon() {	// (that script has run, or is not to)
		this.waits = 0;
		if (this.over)
			return;
		this.busy = true;
		try {
			this.go();
			if (this.ended && !this.waits && !this.over)
				(this.finish(), this.ended.resolve());
		} catch (e) {
			this.stop();
			this.failed(e);
			this.ended && this.ended.reject(e);
		} finally {
			this.busy = false;
		}
	}
	close() {
		if (this.waits || this.busy) {
			this.placed(...this.place());
			this.ended = Promise.withResolvers();
			return this.ended.promise;
		}
		return this.finish();
	}
	finish() {
		const f = this.made(this.text);
		if (this.held)
			patchinto(wrap(f), this.place()[0]);
		else
			this.unended(f);
		this.sync(f);
		this.over = true;
		const l = this.defer.splice(0), next = () => {	// (each in a task of its own, when this has been told of)
			const x = l.shift();
			if (x === undefined)
				return;
			STARTED.delete(x);
			const go = () => queuetask(next);
			SCRIPTRAN.set(x, go);
			PARSERSCRIPT.add(x);	// (in order, not as it comes)
			if (indocument(x))
				scriptinserted(x);
			if (!STARTED.has(x))
				(SCRIPTRAN.delete(x), go());
		};
		l.length && queuetask(next);
	}
	// a script whose end has not come is there and never runs
	unended(f) {
		const t = this.text.toLowerCase(), b = t.lastIndexOf('<script');
		if (this.run && b >= 0 && t.indexOf('</script', b) < 0)
			for (const x of N.descendants(f, 'name', 'script').slice(-1))
				STARTED.add(x);
	}
	stop() {
		this.over = true;
		this.defer = [];
		if (this.waits)
			(SCRIPTRAN.delete(this.waits), GONESCRIPTS.add(this.waits));
	}
	abort() {
		const mid = !this.waits && !this.busy && !this.held && !this.over;
		this.stop();
		if (mid) {
			const f = this.made(this.text.replace(/<\/?$/, ''));
			this.unended(f);
			this.sync(f);
		}
	}
	whole() {	// what has come, without what may yet be another thing
		let s = this.text;
		const c = s.lastIndexOf('<!--');
		if (c >= 0 && s.indexOf('-->', c) < 0)
			s = s.slice(0, c);
		const t = s.toLowerCase(), b = t.lastIndexOf('<script');
		if (b >= 0 && t.indexOf('</script', b) < 0)
			s = s.slice(0, b);
		return s.replace(/(&[#\w]*|<\/?)$/, '');
	}
	show(s) { this.sync(this.made(s)); }
	made(s) { return markupin(s, this.ctx, this.c, this.run, false, this.place()[0]); }
	sync(f) {
		const [parent, before] = this.place();
		this.top = this.level(parent, this.top.filter((n) => N.parent(n) === parent), N.children(f, false), before, this.held);
	}
	// whether what is to go in parent before the node it was to go before
	// still can: that one may have been taken elsewhere since
	placed(parent, before) {
		if (before && N.parent(before) !== parent)
			throw domerr('HierarchyRequestError', 'The node the markup goes before is no longer where it was.');
		return before;
	}
	level(parent, old, now, before, patched) {	// (patched: a template has put its contents in place of others)
		const r = [], w = wrap(parent);
		for (let k = 0; k < now.length; k++) {
			const n = now[k], o = old[k];
			if (o !== undefined && N.kind(o) === N.kind(n) && (N.kind(n) === TEXT || N.name(o) === N.name(n) && N.ns(o) === N.ns(n))) {
				r.push(o);
				if (N.kind(n) !== ELEMENT) {
					const said = this.led !== null && this.led[0] === o ? this.led[1] + N.data(n) : N.data(n);
					if (N.data(o) !== said)
						wrap(o).data = said;
				} else {
					const t = templateholder(o), kids = N.children(templateholder(n), false), had = N.children(t, false);
					if (had.length <= kids.length || patched)
						this.level(t, had, kids, 0, patched);
				}
				continue;
			}
			if (o !== undefined) {	// (put elsewhere, as what a table does not take is)
				for (const x of old.slice(k))
					wrap(x).remove();
				old = old.slice(0, k);
			}
			const l = now.slice(k);
			for (const x of l) {
				const at = this.placed(parent, before), last = at ? N.prev(at) : N.children(parent, false).at(-1) || 0;
				if (k === 0 && this.top.length === 0 && parent === this.place()[0] && x === l[0] && last && N.kind(x) === TEXT && N.kind(last) === TEXT) {
					this.led = [last, N.data(last)];
					wrap(last).data += N.data(x);
					r.push(last);
					continue;
				}
				if (this.run && framedoc(parent) !== this.doc)	// (moved to another document meanwhile: they run in neither)
					for (const s of N.name(x) === 'script' ? [x] : N.kind(x) === ELEMENT ? N.descendants(x, 'name', 'script') : [])
						STARTED.add(s);
				if (this.run)
					for (const s of N.name(x) === 'script' ? [x] : N.kind(x) === ELEMENT ? N.descendants(x, 'name', 'script') : [])
						if (N.ns(s) === 0 && N.attr(s, 'async') === null && !STARTED.has(s)) {
							const type = scripttype(s), src = N.attr(s, 'src') !== null;
							if (type === 'module' || type === 'classic' && src && N.attr(s, 'defer') !== null)
								(STARTED.add(s), this.defer.push(s));
							else if (type === 'classic' && src && !this.held && indocument(parent)) {
								this.waits = s;
								SCRIPTRAN.set(s, () => this.goon());
							}
						}
				w.insertBefore(wrap(x), at ? wrap(at) : null);
				if ((CUSTOM.size || CEREG.size) && N.kind(x) === ELEMENT && !ceindoc(x) && !inert(parent) && cereg(parent)) {	// (constructed though it is in no document)
					ceops++;
					try {
						for (const e of [x, ...N.descendants(x, 'name', '*')]) {
							CEREG.has(e) || CEREG.has(parent) && ceset(e, CEREG.get(parent));
							const d = cestate(e) ? null : cedef(e);
							d && ceupgrade(e, d);
						}
					} finally {
						cedone();
					}
				}
				r.push(x);
				if (this.waits && !STARTED.has(this.waits))	// (one that is not to run)
					(SCRIPTRAN.delete(this.waits), this.waits = 0);
			}
			return r;
		}
		for (const x of old.slice(now.length))
			wrap(x).remove();
		return r;
	}
}

for (const pos of ['', 'Append', 'Prepend', 'Before', 'After', 'ReplaceWith'])
	for (const safe of [true, false]) {
		const inside = pos === '' || pos === 'Append' || pos === 'Prepend', end = 'HTML' + (safe ? '' : 'Unsafe');
		const one = (pos ? pos[0].toLowerCase() + pos.slice(1) : 'set') + end, many = 'stream' + pos + end;
		const iface = (o) => !inside ? 'Node' : o instanceof ShadowRoot ? 'ShadowRoot' : 'Element';
		// [parent, what it is parsed for]; null: nowhere, and nothing is to be done
		const where = (o, op) => {
			const i = idof(o);
			if (!inside) {
				const p = N.parent(i);
				if (p && N.name(p) === 'template' && N.ns(p) === 0)
					throw domerr('HierarchyRequestError', `Failed to execute '${op}' on 'Element': its parent is a template, whose markup goes in its content.`);
				return p ? besideof(i, op) : null;
			}
			if (o instanceof ShadowRoot)
				return [i, idof(o.host)];
			if (pos !== '' && N.name(i) === 'html' && N.ns(i) === 0)
				throw domerr('HierarchyRequestError', `Failed to execute '${op}' on 'Element': the html element holds a head and a body alone.`);
			return [templateholder(i), i];
		};
		const put = (o, p, f) => {
			const w = wrap(p), i = idof(o);
			if (pos === '')
				w.replaceChildren(f);
			else if (pos === 'Append')
				w.append(f);
			else if (pos === 'Prepend')
				w.prepend(f);
			else
				w.insertBefore(f, pos === 'Before' ? o : o.nextSibling);
			if (pos === 'ReplaceWith' && N.parent(i) === p)
				o.remove();
		};
		const methods = {[one](html, options = undefined) {
			const [text, o] = vetmarkup((opneeds(one, iface(this), 1, arguments.length), html), options, iface(this) + ' ' + one, this, safe), at = where(this, one);
			if (at === null || safe && isscript(at[1]))
				return;
			const c = sanitizerof(o.sanitizer, safe), f = markupin(text, at[1], c, o.runScripts, false, at[0]);
			ceops++;	// (what is made is constructed though it goes in no document)
			try {
				if (CUSTOM.size || CEREG.size)
					for (const e of N.descendants(f, 'name', '*')) {
						const d = cedef(e);
						d && ceupgrade(e, d);
					}
				put(this, at[0], wrap(f));
			} finally {
				cedone();
			}
		}, [many](options = undefined) {
			const [, o] = vetmarkup('', options, iface(this) + ' ' + many, this, safe, true);
			const at = where(this, many);
			if (at === null)
				throw domerr('HierarchyRequestError', `Failed to execute '${many}': This node has no parent.`);
			if (isscript(at[1]))
				throw domerr('NotSupportedError', `Failed to execute '${many}': a script's text is not taken from a stream.`);
			const [p, ctx] = at, c = sanitizerof(o.sanitizer, safe), i = idof(this);
			let before = 0;
			if (pos === '')
				wrap(p).replaceChildren();
			else if (pos === 'Prepend')
				before = N.first(p);
			else if (pos === 'Before')
				before = i;
			else if (pos === 'After')
				before = N.next(i);
			else if (pos === 'ReplaceWith') {
				before = N.next(i);
				this.remove();
			}
			const m = new MarkupStream(ctx, c, o.runScripts, () => [p, before]);
			const trying = (f) => { try { return f(); } catch (e) { m.stop(); throw e; } };
			return new WritableStream({start(c) { m.failed = (e) => c.error(e); }, write(s) { trying(() => m.write('' + s)); }, close() { return trying(() => m.close()); }, abort() { m.abort(); }});
		}};
		for (const C of inside ? [Element, ShadowRoot] : [Element, CharacterData])
			for (const k in methods) {
				defineProperty(methods[k], 'length', {value: k === one ? 1 : 0, configurable: true});
				defineProperty(C.prototype, k, {value: methods[k], writable: true, enumerable: true, configurable: true});
			}
	}

for (const safe of [true, false]) {
	const op = safe ? 'parseHTML' : 'parseHTMLUnsafe';
	defineProperty(Document, op, {value: {[op](html, options = undefined) {
		opneeds(op, 'Document', 1, arguments.length);
		const [text, o] = vetmarkup(html, options, 'Document ' + op, null, safe), c = sanitizerof(o.sanitizer, safe);
		const [i, quirks] = N.parsedoc(text, false), d = newdoc(HTMLDocument, HTMLTYPE, i);
		hidden(d, {_url: 'about:blank', _quirks: quirks, _shadowed: true});
		if (c)
			santree(i, c);
		declareshadows(i);
		SANPLAIN.clear();
		return d;
	}}[op], writable: true, enumerable: true, configurable: true});
}
globals({Sanitizer});
