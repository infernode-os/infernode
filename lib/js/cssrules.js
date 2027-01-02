// CSS rules as a page's scripts see them (CSSOM 1 §6.4 and the modules
// that add rules of their own): part of dom.js.
//
// A sheet is its text.  A rule keeps the text it was read from and what
// is in it is split only when asked for; one changed by a script forgets
// its text, and those of the rules it is in, and makes it again when the
// sheet is written back.  What a selector or a media query is in its
// canonical text the host says.

// the first of stops' characters in s from k on that is in no string,
// comment or bracket (s.length: none)
const CSSMARK = /["'\\(){}\[\];,]|\/\*/g;
const CLOSES = {'(': ')', '[': ']', '{': '}'};
const CSSURL = /[^)\\]*(?:\\[^][^)\\]*)*/y;
function cssscan(s, k, stops, open) {
	const st = open || [];
	for (;;) {
		CSSMARK.lastIndex = k;
		const m = CSSMARK.exec(s);
		if (m === null)
			return s.length;
		const c = m[0];
		k = m.index;
		if (st.length === 0 && stops.includes(c))
			return k;
		k++;
		switch (c) {
		case '\\':
			k++;
			break;
		case '"': case "'":
			for (; k < s.length && s[k] !== c && s[k] !== '\n'; k++)
				if (s[k] === '\\')
					k++;
			if (k >= s.length && open)
				open.push(c);
			k++;
			break;
		case '/*':
			k = s.indexOf('*/', k + 1);
			if (k < 0) {
				if (open)
					open.push('*/');
				return s.length;
			}
			k += 2;
			break;
		case '(':
			if (k >= 4 && lower(s.slice(k - 4, k - 1)) === 'url' && !/^\s*["']/.test(s.slice(k, k + 20))) {
				if (k < s.length) {
					CSSURL.lastIndex = k;
					CSSURL.exec(s);
					k = CSSURL.lastIndex;
				}
				if (k >= s.length && open)
					open.push(')');
				k++;
				break;
			}
			st.push(')');
			break;
		case '[': case '{':
			st.push(CLOSES[c]);
			break;
		case ')': case ']': case '}':
			if (st.length && st[st.length - 1] === c)
				st.pop();
		}
	}
}

// what closes s, where it ends with something open
function cssclosed(s) {
	const open = [];
	cssscan(s, 0, '', open);
	return s + open.reverse().join('');
}

const CSSBLANK = /(?:\s+|\/\*[^]*?(?:\*\/|$))*/y;
const CSSBLANKTOP = /(?:\s+|<!--|-->|\/\*[^]*?(?:\*\/|$))*/y;
const CSSDECL = /(?:--(?:[-\w\u0080-\uffff]|\\[^\n])*|-?(?:[a-z_\u0080-\uffff]|\\[^\n])(?:[-\w\u0080-\uffff]|\\[^\n])*)\s*:/iy;

// Text cut into what it holds: rules ({pre, body, t}: body null for a
// statement) and, in a rule that may have them, runs of declarations
// ({decl}).
function cssitems(s, nested) {
	const r = [], blank = nested ? CSSBLANK : CSSBLANKTOP;
	let k = 0, decl = null;
	const declare = (t) => {
		if (decl)
			decl.decl += '; ' + t;
		else
			r.push(decl = {decl: t});
	};
	for (;;) {
		if (k < s.length) {
			blank.lastIndex = k;
			blank.exec(s);
			k = blank.lastIndex;
		}
		if (k >= s.length)
			return r;
		const at = s[k] === '@';
		if (nested && !at) {
			if (s[k] === ';' || s[k] === '}') {
				k++;
				continue;
			}
			CSSDECL.lastIndex = k;
			const d = CSSDECL.test(s), own = d && s.startsWith('--', k);
			const e = cssscan(s, k, own ? ';}' : ';{}');
			if (s[e] !== '{') {
				if (!d)
					r.junk = true;
				else
					declare(e < s.length ? s.slice(k, e) : cssclosed(s.slice(k)));
				k = e + 1;
				continue;
			}
		}
		const e = cssscan(s, k, at ? nested ? ';{}' : ';{' : '{');
		if (s[e] === '{') {
			const f = cssscan(s, e + 1, '}');
			let body = s.slice(e + 1, f), t = s.slice(k, f + 1);
			if (f >= s.length) {
				body = cssclosed(body);
				t = s.slice(k, e + 1) + body + '}';
			}
			r.push({pre: s.slice(k, e), body, t});
			decl = null;
			k = f + 1;
		} else {
			if (at) {
				const pre = e < s.length ? s.slice(k, e) : cssclosed(s.slice(k));
				r.push({pre, body: null, t: pre + ';'});
				decl = null;
			}
			else if (/\S/.test(nocomments(s.slice(k))))
				r.junk = true;	// (what is no rule, at its end)
			k = e + 1;
		}
	}
}

// a style sheet's text split into its rules at the top level
const splitrules = (s) => cssitems(s, false).map((it) => it.t);

const nocomments = (s) => s.includes('/*') ? s.replace(/"(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*'|\/\*[^]*?(?:\*\/|$)/g, (c) => c[0] === '/' ? ' ' : c) : s;
const cssspaced = (s) => nocomments(s).trim().replace(/"(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*'|\s+/g, (c) => c[0] === '"' || c[0] === "'" ? c : ' ');
const cssquote = (s) => '"' + s.replace(/["\\]/g, '\\$&').replace(/[\u0000-\u001f\u007f]/g, (c) => c === '\u0000' ? '\ufffd' : '\\' + c.charCodeAt(0).toString(16) + ' ') + '"';
const cssunescape = (s) => s.replace(/\\(?:([0-9a-f]{1,6})\s?|\n|([^]))/gi, (m, h, c) => h ? codepoint(parseInt(h, 16)) : c || '');
const codepoint = (n) => n === 0 || n > 0x10ffff || n >= 0xd800 && n < 0xe000 ? '\ufffd' : String.fromCodePoint(n);
const CSSID = '(?:--|-?(?:[a-z_\\u0080-\\uffff]|\\\\(?:[0-9a-f]{1,6}\\s?|[^\\n])))(?:[-\\w\\u0080-\\uffff]|\\\\(?:[0-9a-f]{1,6}\\s?|[^\\n]))*';
const CSSSTR = '"(?:[^"\\\\]|\\\\[^])*"|\'(?:[^\'\\\\]|\\\\[^])*\'';
const cssmatch = (re, f = 'i') => new RegExp(re.replace(/ID/g, CSSID).replace(/STR/g, '(?:' + CSSSTR + ')').replace(/URL/g, 'url\\(\\s*(?:' + CSSSTR + '|(?:\\\\[^]|[^()"\'\\s\\\\])*)\\s*\\)'), f);
const cssid = (s) => CSS.escape(s);
const strtext = (s) => cssunescape(s.slice(1, -1));
const urltext = (s) => {	// a url() or a string, as the URL it is
	const m = /^url\(\s*([^]*?)\s*\)$/i.exec(s);
	const t = m ? m[1] : s;
	return /^["']/.test(t) ? strtext(t) : cssunescape(t);
};
const WIDEKEYS = /^(initial|inherit|unset|revert|revert-layer|default)$/i;

// what the host says, and is not asked twice
const SELTEXTS = new Map(), MEDIATEXTS = new Map();
function kept(m, k, f) {
	let r = m.get(k);
	if (r === undefined) {
		if (m.size > 20000)
			m.clear();
		m.set(k, r = f());
	}
	return r;
}
const selectortext = (s, ns, nested) => kept(SELTEXTS, nested + ns + '\u0000' + s, () => N.computed(1, '\u0000selector ' + nested + ns + '\u0000' + nocomments(s)));
const mediatext = (s) => /^\s*$/.test(s) ? '' : kept(MEDIATEXTS, s, () => N.computed(1, '\u0000media ' + nocomments(s)));

// what an object makes when it is first asked for, kept on it (not on its
// class, asked by its prototype)
function keep(o, props) {
	if (Object.hasOwn(o, 'constructor'))
		throw new TypeError('Illegal invocation');
	hidden(o, props);
}

// ---- lists ----

// lists that are what their owner's rules are now
const LISTGET = {
	get(t, k, r) {
		const n = indexed(k);
		return n >= 0 ? t._get()[n] : Reflect.get(t, k, r);
	},
	has(t, k) {
		const n = indexed(k);
		return n >= 0 ? n < t._get().length : k in t;
	},
	ownKeys(t) {
		const r = [];
		for (let k = 0; k < t._get().length; k++)
			r.push(String(k));
		return r.concat(Reflect.ownKeys(t).filter((k) => k !== '_get'));
	},
	getOwnPropertyDescriptor(t, k) {
		const n = indexed(k);
		if (n < 0)
			return k === '_get' ? undefined : Reflect.getOwnPropertyDescriptor(t, k);
		const l = t._get();
		return n < l.length ? {value: l[n], writable: false, enumerable: true, configurable: true} : undefined;
	},
	set(t, k, v, r) { return indexed(k) < 0 && Reflect.set(t, k, v, r); },
	defineProperty(t, k, d) { return indexed(k) < 0 && Reflect.defineProperty(t, k, d); },
	deleteProperty(t, k) {
		const n = indexed(k);
		return n >= 0 ? n >= t._get().length : Reflect.deleteProperty(t, k);
	},
};
class CSSRuleList {
	constructor(key, get) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		Object.defineProperty(this, '_get', {value: get, configurable: true});
		return new Proxy(this, LISTGET);
	}
	get length() { return this._get().length; }
	item(k) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'item' on 'CSSRuleList': 1 argument required, but only 0 present.");
		return this._get()[k >>> 0] || null;
	}
	get [Symbol.toStringTag]() { return 'CSSRuleList'; }
}
CSSRuleList.prototype[Symbol.iterator] = Array.prototype[Symbol.iterator];

class MediaList {
	constructor(key, get, put) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		Object.defineProperty(this, '_get', {value: () => { const t = mediatext(get()); return t === '' ? [] : medialist(t); }, configurable: true});
		hidden(this, {_put: put});
		return new Proxy(this, LISTGET);
	}
	get mediaText() { return this._get().join(', '); }
	set mediaText(v) { this._put(v === null ? '' : mediatext(str(v))); }
	get length() { return this._get().length; }
	item(k) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'item' on 'MediaList': 1 argument required, but only 0 present.");
		return this._get()[k >>> 0] ?? null;
	}
	appendMedium(q) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'appendMedium' on 'MediaList': 1 argument required, but only 0 present.");
		const l = this._get().slice(), t = mediatext(str(q));
		if (t === '' || medialist(t).length !== 1 || l.includes(t))
			return;
		this._put(l.concat(t).join(', '));
	}
	deleteMedium(q) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'deleteMedium' on 'MediaList': 1 argument required, but only 0 present.");
		const t = mediatext(str(q)), l = this._get();
		if (t === '' || medialist(t).length !== 1)
			return;
		if (!l.includes(t))
			throw domerr('NotFoundError', "Failed to execute 'deleteMedium' on 'MediaList': Failed to delete '" + str(q) + "'.");
		this._put(l.filter((x) => x !== t).join(', '));
	}
	toString() { return this.mediaText; }
	get [Symbol.toStringTag]() { return 'MediaList'; }
}
MediaList.prototype[Symbol.iterator] = Array.prototype[Symbol.iterator];
function medialist(t) {
	const l = [];
	for (let k = 0; k <= t.length;) {
		const e = cssscan(t, k, ',');
		l.push(t.slice(k, e).trim());
		k = e + 1;
	}
	return l;
}

class StyleSheetList {
	constructor(key, get) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		Object.defineProperty(this, '_get', {value: get, configurable: true});
		return new Proxy(this, LISTGET);
	}
	get length() { return this._get().length; }
	item(k) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'item' on 'StyleSheetList': 1 argument required, but only 0 present.");
		return this._get()[k >>> 0] || null;
	}
	get [Symbol.toStringTag]() { return 'StyleSheetList'; }
}
StyleSheetList.prototype[Symbol.iterator] = Array.prototype[Symbol.iterator];

// ---- rules ----

class CSSStyleDeclaration {
	constructor(key) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
}

class CSSStyleProperties extends CSSStyleDeclaration {}
class CSSPageDescriptors extends CSSStyleDeclaration {}
class CSSFontFaceDescriptors extends CSSStyleDeclaration {}
class CSSPositionTryDescriptors extends CSSStyleDeclaration {}
class CSSFunctionDescriptors extends CSSStyleDeclaration {
	get result() { return this.getPropertyValue('result'); }
	set result(v) { this.setProperty('result', v); }
}

const RULETYPES = {STYLE_RULE: 1, CHARSET_RULE: 2, IMPORT_RULE: 3, MEDIA_RULE: 4, FONT_FACE_RULE: 5, PAGE_RULE: 6, KEYFRAMES_RULE: 7,
	KEYFRAME_RULE: 8, MARGIN_RULE: 9, NAMESPACE_RULE: 10, COUNTER_STYLE_RULE: 11, SUPPORTS_RULE: 12, FONT_FEATURE_VALUES_RULE: 14};
class CSSRule {
	constructor(key, it, on) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		// _on: the sheet or the rule it is in, null once it is deleted
		hidden(this, {_pre: it.pre, _body: it.body, _t: it.t, _on: on});
	}
	get cssText() { return this._src(); }
	set cssText(v) {}
	get parentRule() { return this._on instanceof CSSRule ? this._on : null; }
	get parentStyleSheet() { return this._on === null ? null : this._on instanceof CSSRule ? this._on.parentStyleSheet : this._on; }
	get type() { return 0; }
	_src() { return this._t === null ? this._t = this._make() : this._t; }
	_make() { return this._t; }
	_touch() {	// something in it is another
		this._t = null;
		this._up();
	}
	_up() {
		if (this._on instanceof CSSRule)
			this._on._touch();
		else if (this._on)
			this._on._write();
	}
	_put(t) {
		this._t = t;
		this._up();
	}
	_ns() { const s = this.parentStyleSheet; return s ? s._nsrules() : ''; }
	// what it is in, as selectors go: 1 a style rule, 2 @scope, 0 neither
	_nest() {
		for (let r = this._on; r instanceof CSSRule; r = r._on)
			if (r instanceof CSSStyleRule)
				return 1;
			else if (r instanceof CSSScopeRule)
				return 2;
		return 0;
	}
	_name(n) { return nocomments(this._pre).trim().slice(n.length + 1).trim(); }
	get [Symbol.toStringTag]() { return this.constructor.name; }
}
for (const k in RULETYPES)
	for (const o of [CSSRule, CSSRule.prototype])
		defineProperty(o, k, {value: RULETYPES[k], enumerable: true});

// declarations asking of an element, in what is of none (Values 5 §9.1)
const OFELEMENT = /(^|;)[^;]*\bsibling-(?:index|count)\([^;]*/gi;
// a rule's block of declarations: get its text, put it
function ruledecls(rule, get, put, o = {}) {
	let of, had, m = null;	// (had: get's own text, of it)
	const read = o.raw ? rawdecls : parsedecls, write = o.raw ? rawtext : unparsedecls;
	const only = (m) => {
		if (o.allow)
			for (const [k, v] of [...m])
				if (!o.allow(k, v))
					m.delete(k);
				else if (o.fix && v[0] !== '')	// (as it is kept)
					m.set(k, [o.fix(k, v[0]), v[1]]);
		return m;
	};
	return styledecl({readonly: false, raw: !!o.raw, fix: o.fix, rule, C: o.C, extra: o.extra, allow: o.allow,
		decls: () => {
			const g = get();
			if (m !== null && g === had)
				return m;
			had = g;
			const t = o.C === CSSPageDescriptors || o.C === CSSFontFaceDescriptors ? g.replace(OFELEMENT, '$1') : g;
			if (m === null || t !== of)
				(of = t, m = only(read(nocomments(t), o.extra, o.allow)));
			return m;
		},
		save: (n) => {
			(m = only(n), of = write(m));
			put(of);
		}});
}
const styleof = (r, f) => r._style || (keep(r, {_style: f()}), r._style);
const inblock = (t) => t ? '{ ' + t + ' }' : '{ }';

// a rule with others in it
class CSSGroupingRule extends CSSRule {
	get cssRules() {
		if (!this._list)
			keep(this, {_list: new CSSRuleList(KEY, () => this._rules())});
		return this._list;
	}
	_decls() { return this._nest() !== 0 || this instanceof CSSScopeRule || infunction(this); }	// it may hold declarations
	_rules() {
		if (!this._kids) {
			const kids = [], nested = this._decls();
			let own = null;
			for (const it of cssitems(this._body || '', nested)) {
				if (it.decl !== undefined && own === null && kids.length === 0 && this instanceof CSSStyleRule) {
					own = it.decl;
					continue;
				}
				const r = newrule(it, this, nested);
				if (r)
					kids.push(r);
			}
			hidden(this, {_kids: kids, _own: own || ''});
		}
		return this._kids;
	}
	_owntext() { return this._rules() && this._own; }
	_make() {
		const own = this._owntext();
		return this._head() + '{ ' + own + (own && !/;\s*$/.test(own) ? '; ' : ' ') + this._kids.map((r) => r._src()).join('\n') + ' }';
	}
	_head() { return this._pre; }
	_inside() { return this._rules().map((r) => r.cssText).filter((t) => t !== '').map((t) => '\n  ' + t).join('') + '\n}'; }
	insertRule(text, index = 0) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'insertRule' on '" + this.constructor.name + "': 1 argument required, but only 0 present.");
		const l = this._rules(), what = "Failed to execute 'insertRule' on '" + this.constructor.name + "': ";
		index = index >>> 0;
		if (index > l.length)
			throw domerr('IndexSizeError', what + 'the index ' + index + ' must be less than or equal to the length of the rule list.');
		const nested = this._nest() !== 0 || this instanceof CSSStyleRule || this instanceof CSSScopeRule;
		const r = parserule(str(text), this, nested, what);
		l.splice(index, 0, r);
		this._touch();
		return index;
	}
	deleteRule(index) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'deleteRule' on '" + this.constructor.name + "': 1 argument required, but only 0 present.");
		const l = this._rules();
		index = index >>> 0;
		if (index >= l.length)
			throw domerr('IndexSizeError', "Failed to execute 'deleteRule' on '" + this.constructor.name + "': the index " + index + ' is greater than the length of the rule list.');
		l.splice(index, 1)[0]._gone();
		this._touch();
	}
}
CSSRule.prototype._gone = function () { (this._src(), this._on = null); };
defineProperty(CSSRule.prototype, '_gone', {enumerable: false});

class CSSStyleRule extends CSSGroupingRule {
	get type() { return 1; }
	_decls() { return true; }
	_nested() { return this._nest(); }
	get selectorText() {
		if (this._sel === undefined)
			hidden(this, {_sel: selectortext(this._pre, this._ns(), this._nest())});
		return this._sel;
	}
	set selectorText(v) {
		v = selectortext(str(v), this._ns(), this._nest());
		if (v === '')
			return;
		this._owntext();
		hidden(this, {_sel: v, _pre: v});
		this._touch();
	}
	get style() {
		return styleof(this, () => ruledecls(this, () => this._owntext(), (t) => { this._owntext(); this._own = t; this._touch(); }));
	}
	set style(v) { this.style.cssText = v; }
	_head() { return this._pre.trim() + ' '; }
	get cssText() {
		const t = this.style.cssText, kids = this._rules();
		if (kids.length === 0)
			return this.selectorText + ' ' + inblock(t);
		return this.selectorText + ' {' + (t ? '\n  ' + t : '') + this._inside();
	}
	set cssText(v) {}
}

// declarations after or without a rule of their own (Nesting 1 §4)
class CSSNestedDeclarations extends CSSRule {
	constructor(key, it, on) {
		super(key, {pre: '', body: it.decl, t: it.decl + ';'}, on);
	}
	get style() {
		strictly(this, CSSNestedDeclarations);
		return styleof(this, () => ruledecls(this, () => this._body, (t) => { this._body = t; this._touch(); }));
	}
	set style(v) { this.style.cssText = v; }
	_make() { return this._body + (/;\s*$/.test(this._body) ? '' : ';'); }
	get cssText() { return this.style.cssText; }
	set cssText(v) {}
}

// @function's: its locals and its result, those of a @media in it too
class CSSFunctionDeclarations extends CSSRule {
	constructor(key, it, on) {
		super(key, {pre: '', body: it.decl, t: it.decl + ';'}, on);
	}
	get style() {
		return styleof(this, () => ruledecls(this, () => declpieces(nocomments(this._body)).filter((d) => !/!\s*important\s*$/i.test(d)).join('; '), (t) => { this._body = t; this._touch(); },
			{raw: true, C: CSSFunctionDescriptors, allow: (k, v) => (k === 'result' || k.startsWith('--')) && !(v && v[1])}));
	}
	set style(v) { this.style.cssText = v; }
	_make() { return this._body + (/;\s*$/.test(this._body) ? '' : ';'); }
	get cssText() { return this.style.cssText; }
	set cssText(v) {}
}
class CSSFunctionRule extends CSSGroupingRule {
	_parts() {
		if (!this._fn)
			hidden(this, {_fn: N.computed(1, '\0fnprelude ' + this._name('function')).split('\u0001')});
		return this._fn;
	}
	_decls() { return true; }
	get name() { return this._parts()[0]; }
	getParameters() {
		const l = this._parts(), r = [];
		for (let i = 2; i + 2 < l.length; i += 3)
			r.push({name: l[i], type: l[i + 1] || '*', ...(l[i + 2] ? {defaultValue: l[i + 2].slice(1)} : {})});
		return r;
	}
	get returnType() { return this._parts()[1] || '*'; }
	get cssText() {
		const type = (t) => t === '*' ? '' : t.includes('|') ? 'type(' + t + ')' : t, ret = type(this.returnType);
		const head = '@function ' + cssid(this.name) + '(' + this.getParameters().map((p) =>
			cssid(p.name) + (type(p.type) && ' ' + type(p.type)) + ('defaultValue' in p ? ': ' + p.defaultValue : '')).join(', ') + ')' + (ret && ' returns ' + ret);
		return head + ' ' + inblock(this._rules().map((r) => r.cssText).filter((t) => t).join(' '));
	}
	set cssText(v) {}
}
const infunction = (on) => { for (; on instanceof CSSRule; on = on.parentRule) if (on instanceof CSSFunctionRule) return true; return false; };

class CSSConditionRule extends CSSGroupingRule {
	get conditionText() { return cssspaced(this._cond()); }
}

class CSSMediaRule extends CSSConditionRule {
	get type() { return 4; }
	_cond() { return mediatext(this._name('media')); }
	get media() {
		if (!this._media)
			keep(this, {_media: new MediaList(KEY, () => this._name('media'), (t) => { this._rules(); this._pre = '@media ' + t + ' '; this._touch(); })});
		return this._media;
	}
	set media(v) { this.media.mediaText = v; }
	get conditionText() { return this.media.mediaText; }
	set conditionText(v) {}
	get matches() { return G.matchMedia(this.conditionText).matches; }
	get cssText() { return '@media ' + this.conditionText + ' {' + this._inside(); }
	set cssText(v) {}
}

class CSSSupportsRule extends CSSConditionRule {
	get type() { return 12; }
	_cond() { return this._name('supports'); }
	get matches() { return CSS.supports(this.conditionText); }
	get cssText() { return '@supports ' + this.conditionText + ' {' + this._inside(); }
	set cssText(v) {}
}

const CONTAINERPRE = cssmatch('^(ID)?(?:\\s+|(?=\\()|$)([^]*)$');
class CSSContainerRule extends CSSConditionRule {
	_parts(t) {
		const m = CONTAINERPRE.exec(t);
		if (!m || /^(not|and|or|none|style|scroll-state)$/i.test(m[1] || '') || /^[-\w]+\(/.test(t))
			return ['', querytext(t)];
		return [m[1] || '', querytext(m[2])];
	}
	get containerName() { const c = this.conditions; return c.length === 1 ? c[0].name : ''; }
	get containerQuery() { const c = this.conditions; return c.length === 1 ? c[0].query : ''; }
	// each condition of the list, any of which will do (Conditional 5)
	get conditions() {
		if (!this._conds)
			keep(this, {_conds: Object.freeze(topcommas(this._name('container')).map((t) => {
				const [name, query] = this._parts(t);
				return {name: name && cssid(cssunescape(name)), query};
			}))});
		return this._conds;
	}
	get conditionText() { return this.conditions.map(({name: n, query: q}) => n + (n && q ? ' ' : '') + q).join(', '); }
	get cssText() { return '@container ' + this.conditionText + ' {' + this._inside(); }
	set cssText(v) {}
}
// a container query, its features written as media features are
function querytext(t) {
	if (/\b(style|scroll-state|anchored)\(/i.test(t)) {
		t = nocomments(t).trim();
		return condtext(t, '') || t;
	}
	t = cssspaced(t);
	const m = t && mediatext(t);
	return m === '' || m === 'not all' || medialist(m).length !== 1 ? t : m;
}
// what is in parentheses in a condition and between them, null if they
// do not match: [text before, function's name, what is in it], ...
function condparts(s) {
	const r = [];
	let at = 0, from = -1, depth = 0;
	for (const m of s.matchAll(/\\[^]|"(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*'|[()]/g)) {
		if (m[0] === '(' && depth++ === 0)
			from = m.index;
		else if (m[0] === ')') {
			if (--depth < 0)
				return null;
			if (depth === 0) {
				const n = /[-\w]*$/.exec(s.slice(at, from))[0];
				r.push([s.slice(at, from - n.length).trim().toLowerCase(), n, s.slice(from + 1, m.index)]);
				at = m.index + 1;
			}
		}
	}
	return depth || s.slice(at).trim() !== '' ? null : r;
}
// condition s inside function kind ('' for none), null for what is none;
// what is not understood in it is as it was written
function condtext(s, kind) {
	const l = condparts(s.trim());
	if (!l || !l.length || !(l.length === 1 ? /^(not)?$/.test(l[0][0]) : l[0][0] === '' && /^(and|or)$/.test(l[1][0]) && l.slice(2).every((x) => x[0] === l[1][0])))
		return null;
	return l.map(([op, n, x]) => {
		const f = lowascii(n), known = kind === '' && /^(style|scroll-state|anchored)$/.test(f);
		const t = n && !known ? null : condtext(x, known ? f : kind) || featuretext(x, known ? f : kind);
		return (op && op + ' ') + (t === null ? n + '(' + x + ')' : f + '(' + t + ')');
	}).join(' ');
}
function featuretext(s, kind) {
	s = s.trim();
	const m = /^([^:<>=]+)(?::([^]*))?$/.exec(s);
	if (kind === '') {
		const t = mediatext('(' + s + ')');
		return t === '' || t === 'not all' ? null : t.replace(/^\(|\)$/g, '');
	}
	if (kind === 'style') {
		if (m)
			return m[1].startsWith('--') ? m[1].trim() + (m[2] === undefined ? '' : ': ' + m[2].trim()) : null;
		const r = s.split(/\s*([<>]=?|=)\s*/);
		return r.length === 3 || r.length === 5 ? r.map((x) => x.trim()).join(' ') : null;
	}
	const v = m && m[2] !== undefined ? m[2].trim().replace(/\s+/g, ' ') : '';
	if (!m || m[2] !== undefined && !v || !(kind === 'anchored' ? /^fallback$/i : /^(stuck|snapped|scrollable|scrolled)$/i).test(m[1].trim()))
		return null;
	return lowascii(m[1].trim()) + (v && ': ' + v.split(' ').map((x) => x.startsWith('--') ? x : lowascii(x)).join(' '));
}

class CSSLayerBlockRule extends CSSGroupingRule {
	get name() { return this._name('layer'); }
	get cssText() { const n = this.name; return '@layer ' + (n && n + ' ') + '{' + this._inside(); }
	set cssText(v) {}
}
class CSSLayerStatementRule extends CSSRule {
	get nameList() {
		if (!this._names)
			keep(this, {_names: Object.freeze(this._name('layer').split(',').map((s) => s.trim()))});
		return this._names;
	}
	get cssText() { return '@layer ' + this.nameList.join(', ') + ';'; }
	set cssText(v) {}
}

class CSSScopeRule extends CSSGroupingRule {
	_ends() {
		if (!this._scope) {
			let t = this._name('scope');
			const r = [null, null];
			for (const k of [0, 1]) {
				if (k === 1) {
					if (!/^to\s*\(/i.test(t))
						break;
					t = t.replace(/^to\s*/i, '');
				}
				if (t[0] === '(') {
					const e = cssscan(t, 1, ')');
					r[k] = selectortext(t.slice(1, e), this._ns(), k === 1 ? 2 : 0) || t.slice(1, e).trim();
					t = t.slice(e + 1).trim();
				}
			}
			hidden(this, {_scope: r});
		}
		return this._scope;
	}
	get start() { return this._ends()[0]; }
	get end() { return this._ends()[1]; }
	get cssText() {
		const [a, b] = this._ends();
		return '@scope' + (a === null ? '' : ' (' + a + ')') + (b === null ? '' : ' to (' + b + ')') + ' {' + this._inside();
	}
	set cssText(v) {}
}

class CSSStartingStyleRule extends CSSGroupingRule {
	get cssText() { return '@starting-style {' + this._inside(); }
	set cssText(v) {}
}

const IMPORTPRE = cssmatch('^@import\\s*(URL|STR)\\s*([^]*)$');
// with how its URL is to be asked for (Values 5 6.1)
const IMPORTMODS = cssmatch('^@import\\s*url\\(\\s*(STR)((?:\\s*(?:cross-origin|integrity|referrer-policy)\\(\\s*(?:STR|[-\\w]+)\\s*\\))+)\\s*\\)\\s*([^]*)$');
// an @import's URL, what follows it, and the URL's modifiers; null if it is none
function importof(s) {
	let m = IMPORTPRE.exec(s);
	if (m)
		return [m[1], m[2], ''];
	if (!(m = IMPORTMODS.exec(s)))
		return null;
	const l = [...m[2].matchAll(/([-a-z]+)\(\s*("[^"]*"|'[^']*'|[-\w]+)\s*\)/gi)].map((x) => [lower(x[1]), /^["']/.test(x[2]) ? cssquote(strtext(x[2])) : lower(x[2])]).sort((a, b) => a[0] < b[0] ? -1 : 1);
	for (let i = 1; i < l.length; i++)
		if (l[i][0] === l[i-1][0])
			return null;
	return [m[1], m[3], l.map(([k, v]) => ' ' + k + '(' + v + ')').join('')];
}
class CSSImportRule extends CSSRule {
	get type() { return 3; }
	_parts() {
		if (this._of === this._pre)
			return this._cut;
		const m = importof(nocomments(this._pre).trim());
		const r = {url: m ? urltext(m[0]) : '', mods: m ? m[2] : '', layer: null, sup: null, media: ''};
		let t = m ? m[1].trim() : '';
		// (what follows the URL where it is not what it looks like is media)
		let l = cssmatch('^layer(?:\\(\\s*(ID(?:\\.ID)*)\\s*\\)|(?![-\\w(\\\\]))\\s*').exec(t);
		if (l) {
			r.layer = l[1] ? l[1].split('.').map((x) => cssid(cssunescape(x))).join('.') : '';
			t = t.slice(l[0].length);
		}
		if (/^supports\(/i.test(t)) {
			const e = cssscan(t, 9, ')');
			r.sup = cssspaced(t.slice(9, e));
			t = t.slice(e + 1).trim();
		}
		r.media = t;
		hidden(this, {_cut: r, _of: this._pre});
		return r;
	}
	get href() { return this._parts().url; }
	get media() {
		if (!this._media)
			keep(this, {_media: new MediaList(KEY, () => this._parts().media, (t) => { const p = this._parts(); this._pre = this._text(p, t); this._touch(); })});
		return this._media;
	}
	set media(v) { this.media.mediaText = v; }
	get layerName() { return this._parts().layer; }
	get supportsText() { return this._parts().sup; }
	get styleSheet() {
		const sup = this._parts().sup;
		if (sup !== null && !CSS.supports(sup))
			return null;
		if (!this._sheet) {
			const sh = new CSSStyleSheet();
			(sh._by = this, sh._href = underbase(this.href, this.parentStyleSheet), sh._constructed = false);
			keep(this, {_sheet: sh});
		}
		return this._sheet;
	}
	_text(p, media) {
		return '@import url(' + cssquote(p.url) + p.mods + ')' + (p.layer === null ? '' : p.layer === '' ? ' layer' : ' layer(' + p.layer + ')') +
			(p.sup === null ? '' : ' supports(' + p.sup + ')') + (media ? ' ' + media : '');
	}
	_make() { return this._pre + ';'; }
	get cssText() { return this._text(this._parts(), this.media.mediaText) + ';'; }
	set cssText(v) {}
}

const NAMESPACEPRE = cssmatch('^@namespace\\s*(?:(ID)\\s*)??(URL|STR)\\s*$');
class CSSNamespaceRule extends CSSRule {
	get type() { return 10; }
	_parts() { return NAMESPACEPRE.exec(nocomments(this._pre).trim()) || ['', '', '""']; }
	get prefix() { return cssunescape(this._parts()[1] || ''); }
	get namespaceURI() { return urltext(this._parts()[2]); }
	get cssText() { const p = this.prefix; return '@namespace ' + (p && cssid(p) + ' ') + 'url(' + cssquote(this.namespaceURI) + ');'; }
	set cssText(v) {}
}

// a rule that is a name and descriptors
class CSSDescriptors extends CSSRule {
	get style() {
		return styleof(this, () => ruledecls(this, () => this._body, (t) => { this._body = t; this._touch(); }, this._how()));
	}
	set style(v) { this.style.cssText = v; }
	_how() { return {raw: true}; }
	_make() { return this._pre.trim() + ' ' + inblock(this._body); }
	get cssText() { return cssspaced(this._pre) + ' ' + inblock(this.style.cssText); }
	set cssText(v) {}
}
const FACERULES = new Set(['font-family', 'src', 'font-style', 'font-weight', 'font-stretch', 'font-width', 'unicode-range', 'font-feature-settings', 'font-variation-settings',
	'font-named-instance', 'font-display', 'font-language-override', 'ascent-override', 'descent-override', 'line-gap-override', 'size-adjust', 'font-variant',
	'superscript-position-override', 'subscript-position-override', 'superscript-size-override', 'subscript-size-override']);
// A descriptor of a font's weight, width or style as it is kept, null for
// one that is none (Fonts 4 §4.4): the property's values, or two for a
// range, and auto; another descriptor as it is
const FACEITEM = {}, FACETECH = /^(?:features-(?:opentype|aat|graphite)|color-(?:colrv[01]|svg|sbix|cbdt)|variations|palettes|incremental(?:-(?:patch|range|auto))?)$/;
// a font's src: those of its items that are ones (Fonts 4 §4.3.1), null for none
function facesrc(v) {
	const at = FACEITEM.re = FACEITEM.re || cssmatch('^(?:(URL|(?:url|src)\\(\\s*STR(?:\\s*(?:cross-origin|referrer-policy|integrity)\\((?:[^()"\']|STR)*\\))*\\s*\\))|local\\(\\s*(STR|ID(?:\\s+ID)*)\\s*\\))(?:\\s*format\\(\\s*(STR|[-\\w]+)\\s*\\))?(?:\\s*tech\\(\\s*([-\\w]+(?:\\s*,\\s*[-\\w]+)*)\\s*\\))?$');
	const r = [];
	for (const s of nocomments(v).match(/(?:[^,("']|\((?:[^()"']|\([^()]*\)|"(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*')*\)|"(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*')+/g) || []) {
		const m = at.exec(s.trim());
		if (!m)
			continue;
		const [, url, local, format, tech] = m;
		if (local !== undefined && (format !== undefined || tech !== undefined || WIDEKEYS.test(local)))
			continue;
		if (format !== undefined && !/^["']/.test(format) && !/^(?:collection|embedded-opentype|opentype|svg|truetype|woff2?)$/i.test(format))
			continue;
		if (tech !== undefined && !tech.split(',').every((t) => FACETECH.test(lowascii(t.trim()))))
			continue;
		r.push((url === undefined ? 'local(' + cssquote(/^["']/.test(local) ? strtext(local) : cssunescape(local.replace(/\s+/g, ' '))) + ')' :
			/^url\([^()]*\)$/i.test(url) || /^url\(\s*["']/i.test(url) && !/["']\s+[-\w]+\(/.test(url) ? 'url(' + cssquote(urltext(url)) + ')' : url) +
			(format === undefined ? '' : ' format(' + cssquote(/^["']/.test(format) ? strtext(format) : lowascii(format)) + ')') +
			(tech === undefined ? '' : ' tech(' + lowascii(tech).replace(/\s*,\s*/g, ', ') + ')'));
	}
	return r.length ? r.join(', ') : null;
}
function facedesc(name, v) {
	if (name === 'src')
		return facesrc(v);
	const prop = {'font-weight': 'font-weight', 'font-stretch': 'font-stretch', 'font-width': 'font-stretch', 'font-style': 'font-style'}[name];
	if (name === 'unicode-range')
		return v.replace(/u\+([\da-f]*)(\?+)/gi, (m, a, b) => 'U+' + a + b.replace(/\?/g, '0') + '-' + a + b.replace(/\?/g, 'F'))
			.replace(/u\+0*(?=[\da-f?])/gi, 'U+').replace(/-0*(?=[\da-f])/gi, '-').replace(/[a-f]/g, (c) => c.toUpperCase());
	if (name === 'font-feature-settings' || name === 'font-variation-settings') {
		const d = declared(name, v);
		return d ? d.text : null;
	}
	if (name === 'ascent-override' || name === 'descent-override' || name === 'line-gap-override' || name === 'size-adjust')
		return lowascii(v) === 'normal' && name !== 'size-adjust' ? 'normal' : /^\+?(\d+\.?\d*|\.\d+)(e[-+]?\d+)?%$/i.test(v) || /^calc\(/i.test(v) ? v : null;
	if (prop === undefined)
		return v;
	const w = v.trim().match(/(?:[^\s(]|\((?:[^()]|\([^()]*\))*\))+/g) || [];
	if (w.length === 1 && lowascii(w[0]) === 'auto')
		return 'auto';
	const obl = prop === 'font-style' && lowascii(w[0] || '') === 'oblique';
	if (obl)
		w.shift();
	if (w.length > 2 || !w.length && !obl)
		return null;
	const r = [];
	for (const x of w) {
		const d = /^(?:inherit|initial|unset|revert|revert-layer|lighter|bolder)$/i.test(x) ? null : declared(prop, obl ? 'oblique ' + x : x);
		if (!d || (obl || w.length > 1) && /^[a-z]/i.test(x) && !/^calc\(/i.test(x))
			return null;
		r.push(obl ? d.text === 'normal' ? '0deg' : d.text.replace(/^oblique\s+/, '') : d.text);	// (no slant alone is normal)
	}
	if (obl && r.length && r.every((x) => x === 'normal' || /^-?0(deg|rad|grad|turn)$/.test(x)))
		return 'normal';
	return (obl ? ['oblique'] : []).concat(r.length > 1 && r[0] === r[1] ? [r[0]] : r).join(' ');
}
class CSSFontFaceRule extends CSSDescriptors {
	get type() { return 5; }
	_how() { return {raw: true, C: CSSFontFaceDescriptors, fix: facedesc, allow: (k, v) => FACERULES.has(k) && !(v && v[0] !== '' && facedesc(k, v[0]) === null)}; }
}
const INTRY = /^(inset|top$|left$|right$|bottom$|margin|(min-|max-)?(width|height|inline-size|block-size)$|align-self$|justify-self$|place-self$|position-anchor$|position-area$)/;
class CSSPositionTryRule extends CSSDescriptors {
	get name() { return cssid(cssunescape(this._name('position-try'))); }
	_how() { return {C: CSSPositionTryDescriptors, allow: (k, v) => INTRY.test(k) && !(v && v[1])}; }
}
for (const C of [CSSFontFaceRule, CSSPositionTryRule]) {	// (what they have in common is no interface of its own)
	for (const k of Reflect.ownKeys(CSSDescriptors.prototype))
		if (!Object.prototype.hasOwnProperty.call(C.prototype, k))
			Object.defineProperty(C.prototype, k, Object.getOwnPropertyDescriptor(CSSDescriptors.prototype, k));
	Object.setPrototypeOf(C, CSSRule);
	Object.setPrototypeOf(C.prototype, CSSRule.prototype);
}
class CSSFontPaletteValuesRule extends CSSRule {
	get name() { return cssunescape(this._name('font-palette-values')); }
	// a descriptor's last value that is one
	_last(n, f) {
		let r = '';
		for (const d of declpieces(nocomments(this._body)))
			for (const [k, [v]] of rawdecls(d))
				if (k === n)
					r = f(v) || r;
		return r;
	}
	get fontFamily() {
		const generic = /^(?:serif|sans-serif|system-ui|cursive|fantasy|math|monospace|ui-(?:serif|sans-serif|monospace|rounded)|generic\(.*\)|inherit|initial|unset|revert|revert-layer|default)$/i;
		return this._last('font-family', (v) => {
			const l = v.match(/(?:[^,"']|"(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*')+/g) || [];
			return l.length && l.every((s) => !generic.test(s.trim())) && declared('font-family', v) ? v : '';
		});
	}
	get basePalette() { return this._last('base-palette', (v) => /^(?:\d+|light|dark)$/i.test(v) ? v : ''); }
	get overrideColors() {
		return this._last('override-colors', (v) => {
			const r = [];
			for (const s of v.match(/(?:[^,(]|\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))+/g) || []) {
				const m = /^\s*(\d+)\s+([^]*)$/.exec(s), d = m && declared('color', m[2].trim());
				if (!d || /\b(?:currentcolor|light-dark|canvas(?:text)?|(?:link|visited|active)text|button(?:face|text|border)|field(?:text)?|highlight(?:text)?|selecteditem(?:text)?|mark(?:text)?|graytext|accentcolor(?:text)?|inherit|initial|unset|revert|revert-layer)\b/i.test(m[2]))
					return '';
				r.push(m[1] + ' ' + d.text);
			}
			return r.join(', ');
		});
	}
	get cssText() {
		let s = '@font-palette-values ' + cssid(this.name) + ' {';
		for (const [k, v] of [['font-family', this.fontFamily], ['base-palette', this.basePalette], ['override-colors', this.overrideColors]])
			if (v)
				s += ' ' + k + ': ' + v + ';';
		return s + ' }';
	}
	set cssText(v) {}
}
class CSSPropertyRule extends CSSRule {
	get name() { return cssunescape(this._name('property')); }
	_get(n) { const v = rawdecls(nocomments(this._body)).get(n); return v ? v[0] : null; }
	get syntax() { const v = this._get('syntax'); return v === null ? '' : strtext(v); }
	get inherits() { return /^true$/i.test(this._get('inherits') || ''); }
	get initialValue() { return this._get('initial-value'); }
	get cssText() {
		const v = this.initialValue;
		return '@property ' + cssid(this.name) + ' { syntax: ' + cssquote(this.syntax) + '; inherits: ' + this.inherits + ';' + (v === null ? '' : ' initial-value: ' + v + ';') + ' }';
	}
	set cssText(v) {}
}
class CSSViewTransitionRule extends CSSRule {
	_get(n) { return (rawdecls(nocomments(this._body)).get(n) || [''])[0]; }
	get navigation() { return lower(this._get('navigation')); }
	get types() {
		if (!this._types)
			keep(this, {_types: Object.freeze(this._get('types').split(/\s+/).filter((x) => x && lower(x) !== 'none'))});
		return this._types;
	}
	get cssText() {
		const n = this.navigation, t = this._get('types');
		return '@view-transition {' + (n ? ' navigation: ' + n + ';' : '') + (t ? ' types: ' + t + ';' : '') + ' }';
	}
	set cssText(v) {}
}

const FEATUREKINDS = {annotation: 'annotation', ornaments: 'ornaments', stylistic: 'stylistic', swash: 'swash', 'character-variant': 'characterVariant', styleset: 'styleset'};
class CSSFontFeatureValuesMap extends Map {
	constructor(key, l, put) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
		super();
		for (const [k, v] of l)
			super.set(k, v);
		hidden(this, {_put: put});
	}
	set(k, v) {
		super.set(str(k), (typeof v === 'object' && v ? [...v] : [v]).map((x) => x >>> 0));
		if (this._put)
			this._put();
		return this;
	}
	delete(k) { const r = super.delete(str(k)); this._put(); return r; }
	clear() { super.clear(); this._put(); }
	get [Symbol.toStringTag]() { return 'CSSFontFeatureValuesMap'; }
}
class CSSFontFeatureValuesRule extends CSSRule {
	get type() { return 14; }
	get fontFamily() { return this._name('font-feature-values').split(',').map((s) => s.trim()).map((s) => /^["']/.test(s) ? cssquote(strtext(s)) : s).join(', '); }
	set fontFamily(v) { this._maps(); this._pre = '@font-feature-values ' + str(v) + ' '; this._touch(); }
	_maps() {
		if (!this._m) {
			const l = {};
			for (const k in FEATUREKINDS)
				l[k] = new Map();
			for (const it of cssitems(this._body, true)) {
				const k = it.pre && lower(nocomments(it.pre).trim().slice(1));
				if (!l[k] || it.body === null || it.body === undefined)
					continue;
				for (const p of declpieces(nocomments(it.body))) {
					const m = cssmatch('^\\s*(ID)\\s*:\\s*(\\d+(?:\\s+\\d+)*)\\s*$').exec(p), v = m && m[2].split(/\s+/).map(Number);
					if (m && (k === 'styleset' || v.length === 1 || k === 'character-variant' && v.length === 2))
						l[k].set(cssunescape(m[1]), v);
				}
			}
			const m = {};
			for (const k in l)
				m[k] = new CSSFontFeatureValuesMap(KEY, l[k], () => this._touch());
			hidden(this, {_m: m});
		}
		return this._m;
	}
	_make() { return this.cssText; }
	get cssText() {
		const m = this._maps();
		let s = '@font-feature-values ' + this.fontFamily + ' {';
		for (const k in m)
			if (m[k].size)
				s += ' @' + k + ' {' + [...m[k]].map(([n, v]) => ' ' + cssid(n) + ': ' + v.join(' ') + ';').join('') + ' }';
		return s + ' }';
	}
	set cssText(v) {}
}
for (const k in FEATUREKINDS)
	defineProperty(CSSFontFeatureValuesRule.prototype, FEATUREKINDS[k], {get() { return this._maps()[k]; }, enumerable: true, configurable: true});

// ---- @keyframes (Animations 1 §6) ----

const FRAMEKEY = /^\s*(?:(from)|(to)|([-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?)%)\s*$/i;
const FRAMERANGE = /^\s*(entry|exit|cover|contain|entry-crossing|exit-crossing|scroll)\s+([-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?)%\s*$/i;
function framekeys(s) {	// its canonical text, null if it is none
	const l = [];
	const calcs = [];	// a calc(), its commas its own
	s = nocomments(s).replace(/(?:calc|min|max|clamp|round|mod|rem)(\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))/gi, (c) => '\0' + (calcs.push(c) - 1) + '\0');
	for (const p of s.split(',')) {
		const c = /^\s*(?:(entry|exit|cover|contain|entry-crossing|exit-crossing|scroll)\s+)?\0(\d+)\0\s*$/i.exec(p);
		if (c) {
			if (!CSS.supports('font-stretch', calcs[c[2]]))	// (which takes a percentage)
				return null;
			l.push((c[1] ? lower(c[1]) + ' ' : '') + calcs[c[2]]);
			continue;
		}
		const m = FRAMEKEY.exec(p), r = m ? null : FRAMERANGE.exec(p);
		if (r) {
			l.push(lower(r[1]) + ' ' + +r[2] + '%');
			continue;
		}
		if (!m)
			return null;
		const n = m[1] ? 0 : m[2] ? 100 : +m[3];
		if (!(n >= 0 && n <= 100))
			return null;
		l.push(+n.toFixed(6) + '%');
	}
	return l.join(', ');
}
const NOTINFRAMES = (k) => !/^animation(?!-(timing-function|composition)$)/.test(k);
class CSSKeyframeRule extends CSSRule {
	get type() { return 8; }
	get keyText() { return framekeys(this._pre) || ''; }
	set keyText(v) {
		v = framekeys(str(v));
		if (v === null)
			throw domerr('SyntaxError', "Failed to set the 'keyText' property on 'CSSKeyframeRule': The key '" + v + "' is invalid and cannot be parsed");
		this._pre = v + ' ';
		this._touch();
	}
	get style() {
		return styleof(this, () => ruledecls(this, () => this._body, (t) => { this._body = t; this._touch(); }, {allow: (k, v) => NOTINFRAMES(k) && !(v && v[1])}));
	}
	set style(v) { this.style.cssText = v; }
	_make() { return this._pre + inblock(this._body); }
	get cssText() { return this.keyText + ' ' + inblock(this.style.cssText); }
	set cssText(v) {}
}
const FRAMESPRE = cssmatch('^@(-webkit-)?keyframes\\s*(?:(ID)|(?!""|\'\')(STR))\\s*$');
function framesneed(r, what, a) {
	if (!(r instanceof CSSKeyframesRule))
		throw new TypeError('Illegal invocation');
	if (a.length === 0)
		throw new TypeError("Failed to execute '" + what + "' on 'CSSKeyframesRule': 1 argument required, but only 0 present.");
}
class CSSKeyframesRule extends CSSRule {
	constructor(key, it, on) {
		super(key, it, on);
		const me = new Proxy(this, {
			get(t, k, r) {
				const n = indexed(k);
				return n >= 0 ? r._rules()[n] : Reflect.get(t, k, r);
			},
			has(t, k) { const n = indexed(k); return n >= 0 ? n < t._rules().length : k in t; },
		});
		hidden(this, {_me: me});
		return me;
	}
	get type() { return 7; }
	get length() { return this._rules().length; }
	_rules() {
		if (!this._kids) {
			const l = [];
			for (const it of cssitems(this._body, false))
				if (it.body !== null && it.pre[0] !== '@' && framekeys(it.pre) !== null)
					l.push(new CSSKeyframeRule(KEY, it, this._me));
			keep(this, {_kids: l});
		}
		return this._kids;
	}
	get cssRules() {
		if (!this._list)
			keep(this, {_list: new CSSRuleList(KEY, () => this._rules())});
		return this._list;
	}
	get name() {
		const m = FRAMESPRE.exec(nocomments(this._pre).trim());
		return m ? m[2] !== undefined ? cssunescape(m[2]) : strtext(m[3]) : '';
	}
	set name(v) {
		v = str(v);
		this._rules();
		this._pre = '@keyframes ' + framesname(v) + ' ';
		this._touch();
	}
	_make() { return this._pre + '{ ' + this._rules().map((r) => r._src()).join('\n') + ' }'; }
	get cssText() { return '@keyframes ' + framesname(this.name) + ' { ' + this._rules().map((r) => '\n  ' + r.cssText).join('') + '\n}'; }
	set cssText(v) {}
	appendRule(t) {
		framesneed(this, 'appendRule', arguments);
		const l = cssitems(str(t), false);
		if (l.junk || l.length !== 1 || l[0].body === null || framekeys(l[0].pre) === null)
			return;
		this._rules().push(new CSSKeyframeRule(KEY, l[0], this._me));
		this._touch();
	}
	_at(sel) {
		const k = framekeys(str(sel)), l = this._rules();
		for (let i = l.length - 1; k !== null && i >= 0; i--)
			if (l[i].keyText === k)
				return i;
		return -1;
	}
	deleteRule(sel) {
		framesneed(this, 'deleteRule', arguments);
		const i = this._at(sel);
		if (i < 0)
			return;
		this._rules().splice(i, 1)[0]._gone();
		this._touch();
	}
	findRule(sel) { framesneed(this, 'findRule', arguments); const i = this._at(sel); return i < 0 ? null : this._rules()[i]; }
}
CSSKeyframesRule.prototype[Symbol.iterator] = Array.prototype[Symbol.iterator];
const framesname = (s) => s === '' || WIDEKEYS.test(s) || /^none$/i.test(s) ? cssquote(s) : cssid(s);

// @counter-style (Counter Styles 3 §9): a descriptor set to what is not
// one is left as it was
const CSSYM = '(?:"(?:[^"\\\\\\n]|\\\\.)*"|\'(?:[^\'\\\\\\n]|\\\\.)*\'|url\\(\\s*(?:"[^"]*"|\'[^\']*\'|[^"\'()\\s]*)\\s*\\)|' +
	'(?!(?:initial|inherit|unset|revert|revert-layer|default)(?![-\\w]))-?[a-z_\\u0080-\\uffff][-\\w\\u0080-\\uffff]*)';
// (a counter style's name, which no word for all properties is)
const CSNAME = '(?!(?:none|initial|inherit|unset|revert|revert-layer|default)\\s*$)-?(?:[a-z_\\u0080-\\uffff]|\\\\[^\\n])(?:[-\\w\\u0080-\\uffff]|\\\\[^\\n])*';
const CSIMAGE = '(?:repeating-)?(?:linear|radial|conic)-gradient\\((?:[^()]|\\([^()]*\\))*\\)';
const CSNUM = '[-+]?\\d+', CSNAT = '\\+?\\d+';
const csmatch = (v, re) => new RegExp('^\\s*(?:' + re + ')\\s*$', 'i').test(v);
const CSKINDS = {
	system: 'cyclic|numeric|alphabetic|symbolic|additive|fixed(?:\\s+' + CSNUM + ')?|extends\\s+' + CSNAME,
	negative: CSSYM + '(?:\\s*' + CSSYM + ')?',
	prefix: CSSYM + '|' + CSIMAGE,
	suffix: CSSYM + '|' + CSIMAGE,
	range: 'auto|(?:infinite|' + CSNUM + ')\\s+(?:infinite|' + CSNUM + ')(?:\\s*,\\s*(?:infinite|' + CSNUM + ')\\s+(?:infinite|' + CSNUM + '))*',
	pad: CSNAT + '\\s*' + CSSYM + '|' + CSSYM + '\\s*' + CSNAT,
	fallback: CSNAME,
	symbols: CSSYM + '(?:\\s*' + CSSYM + ')*',
	'additive-symbols': '(?:' + CSNAT + '\\s*' + CSSYM + '|' + CSSYM + '\\s*' + CSNAT + ')(?:\\s*,\\s*(?:' + CSNAT + '\\s*' + CSSYM + '|' + CSSYM + '\\s*' + CSNAT + '))*',
	'speak-as': 'auto|bullets|numbers|words|spell-out|' + CSNAME,
};

// the pairs of an integer and a symbol in v, the integer first
const csparts = (v) => (v.match(new RegExp(CSNAT + '\\s*' + CSSYM + '|' + CSSYM + '\\s*' + CSNAT, 'gi')) || []).map((x) => {
	const m = new RegExp('^(' + CSNAT + ')\\s*([^]*)$').exec(x) || (([, s, k]) => [x, k, s])(new RegExp('^([^]*?)\\s*(' + CSNAT + ')$').exec(x));
	return +m[1] + ' ' + m[2];
});
// whether one of range's v ends before it begins
const csbackward = (v) => lower(v).trim() !== 'auto' && v.split(',').some((r) => {
	const [a, b] = r.trim().split(/\s+/);
	return /\d/.test(a) && /\d/.test(b) && +a > +b;
});
const NOCOUNTER = /^(none|decimal|disc|square|circle|disclosure-open|disclosure-closed|initial|inherit|unset|revert|revert-layer|default)$/i;
class CSSCounterStyleRule extends CSSRule {
	get type() { return 11; }
	get name() {
		const m = /^\s*@counter-style\s+([^\s{]+)/i.exec(this._t);
		return m ? m[1] : '';
	}
	set name(v) {
		v = String(v);
		if (!csmatch(v, '-?[a-z_\\u0080-\\uffff][-\\w\\u0080-\\uffff]*') ||
		    NOCOUNTER.test(v))
			return;
		this._save(this._decls(), v);
	}
	_decls() {
		const k = this._t.indexOf('{'), e = this._t.lastIndexOf('}'), m = new Map();
		if (k < 0)
			return m;
		const re = /([-\w]+)\s*:\s*((?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|[^;"'])*)(?:;|$)/g;
		const body = this._t.slice(k + 1, e < 0 ? undefined : e).replace(/\/\*[^]*?\*\//g, ' ');
		for (let d; (d = re.exec(body)) !== null;) {
			const n = d[1].toLowerCase();
			if (CSKINDS[n] !== undefined && !/\bsibling-(?:index|count)\(/i.test(d[2]) && csmatch(d[2], CSKINDS[n])) {
				let v = d[2].trim();
				if (n === 'range' && csbackward(v))
					continue;
				v = v.replace(/^url\(\s*(?:'([^']*)'|([^"'()\s]*))\s*\)$/i, (m, a, b) => 'url("' + (a ?? b) + '")');
				if (n === 'pad' || n === 'additive-symbols') {	// (each integer first, and those of a tuple in falling order)
					const l = csparts(v);
					if (n === 'additive-symbols' && l.some((x, i) => i > 0 && parseInt(x) >= parseInt(l[i - 1])))
						continue;
					v = l.join(', ');
				}
				m.delete(n);
				m.set(n, v);
			}
		}
		return m;
	}
	_save(m, name) {
		this._put('@counter-style ' + name + ' { ' + [...m].map(([k, v]) => k + ': ' + v + ';').join(' ') + ' }');
	}
	_get(n) { return this._decls().get(n) || ''; }
	_set(n, v) {
		v = String(v).trim();
		const m = this._decls(), kind = (m.get('system') || 'symbolic').split(/\s+/)[0].toLowerCase();
		if (!csmatch(v, CSKINDS[n]))
			return;
		if (n === 'system' && v.split(/\s+/)[0].toLowerCase() !== kind)
			return;	// (which algorithm it is stays)
		if (n === 'symbols' && (kind === 'numeric' || kind === 'alphabetic') && v.match(new RegExp(CSSYM, 'gi')).length < 2)
			return;
		if ((n === 'symbols' || n === 'additive-symbols') && kind === 'extends')
			return;
		if (n === 'additive-symbols') {
			const w = v.replace(new RegExp(CSSYM, 'gi'), ' ').split(',').map(Number);
			if (w.some((x, i) => i > 0 && x >= w[i - 1]))
				return;
		}
		if (n === 'range' && csbackward(v))
			return;
		m.set(n, v);
		this._save(m, this.name);
	}
	get cssText() {
		return '@counter-style ' + this.name + ' { ' + [...this._decls()].map(([k, v]) => k + ': ' + v + '; ').join('') + '}';
	}
}
for (const n of Object.keys(CSKINDS))
{
	const k = n.replace(/-(.)/, (x, c) => c.toUpperCase());
	Object.defineProperty(CSSCounterStyleRule.prototype, k, {get: getter(k, function () { return this._get(n); }).get,
		set: setter(k, function (v) { this._set(n, v); }), configurable: true, enumerable: true});
}

// @page and its margin boxes (CSSOM 1 §6.4.6)
const PAGESEL = /^(?:(?:-?[a-z_\u0080-\uffff][-\w\u0080-\uffff]*)?(?::(?:first|left|right|blank))*(?:\s*,\s*(?=\S)(?:-?[a-z_\u0080-\uffff][-\w\u0080-\uffff]*)?(?::(?:first|left|right|blank))*)*)?$/i;
const MARGINBOX = /^@((?:top|bottom)-(?:left-corner|left|center|right|right-corner)|(?:left|right)-(?:top|middle|bottom))\s*$/i;
const PAPERS = '(?:a5|a4|a3|b5|b4|jis-b5|jis-b4|letter|legal|ledger)';
const pageextra = (n, v) => {	// @page's own descriptors: their text, null for a bad value, undefined for another name
	if (n !== 'size' && n !== 'page-orientation')
		return undefined;
	if (v === null)
		return null;
	v = lower(v).replace(/\s+/g, ' ').trim();
	if (n === 'page-orientation')
		return /^(upright|rotate-left|rotate-right)$/.test(v) ? v : null;
	if (v === 'auto' || new RegExp('^(?:' + PAPERS + '|portrait|landscape|' + PAPERS + ' landscape)$').test(v))
		return v;
	let m = new RegExp('^(?:(' + PAPERS + ') portrait|portrait (' + PAPERS + '))$').exec(v);
	if (m)
		return m[1] || m[2];
	m = new RegExp('^landscape (' + PAPERS + ')$').exec(v);
	if (m)
		return m[1] + ' landscape';
	const d = v === '' ? null : declared('border-spacing', v);
	return d ? d.text : null;
};
const pagestyle = (box) => box ? {allow: () => true} : {C: CSSPageDescriptors, extra: pageextra, allow: () => true};	// (whatever it says is kept, in use there or not)
class CSSMarginRule extends CSSRule {
	get type() { return 9; }
	get name() { return lower(nocomments(this._pre).trim().slice(1)); }
	get style() {
		return styleof(this, () => ruledecls(this, () => this._body, (t) => { this._body = t; this._touch(); }, pagestyle(true)));
	}
	set style(v) { this.style.cssText = v; }
	_make() { return this._pre + inblock(this._body); }
	get cssText() { return '@' + this.name + ' ' + inblock(this.style.cssText); }
	set cssText(v) {}
}
class CSSPageRule extends CSSGroupingRule {
	get type() { return 6; }
	_rules() {
		if (!this._kids) {
			const kids = [], own = [];
			for (const it of cssitems(this._body, true))
				if (it.decl !== undefined)
					own.push(it.decl);
				else if (it.body !== null && MARGINBOX.test(nocomments(it.pre)))
					kids.push(new CSSMarginRule(KEY, it, this));
			keep(this, {_kids: kids, _own: own.join('; ')});
		}
		return this._kids;
	}
	get selectorText() { return this._name('page').replace(/:[a-z]+/gi, lower).replace(/\s*,\s*/g, ', '); }
	set selectorText(v) {
		v = str(v).trim();
		if (!PAGESEL.test(v))
			return;
		this._rules();
		this._pre = '@page ' + (v && v + ' ');
		this._touch();
	}
	get style() {
		return styleof(this, () => ruledecls(this, () => this._owntext(), (t) => { this._owntext(); this._own = t; this._touch(); }, pagestyle(false)));
	}
	set style(v) { this.style.cssText = v; }
	get cssText() {
		const t = this.style.cssText, sel = this.selectorText;
		return '@page ' + (sel && sel + ' ') + '{ ' + (t && t + ' ') + this._rules().map((r) => r.cssText + ' ').join('') + '}';
	}
	set cssText(v) {}
	insertRule(t, k = 0) {
		const l = this._rules(), what = "Failed to execute 'insertRule' on 'CSSPageRule': ";
		k = k >>> 0;
		if (k > l.length)
			throw domerr('IndexSizeError', what + 'the index ' + k + ' must be less than or equal to the length of the rule list.');
		const it = cssitems(str(t), true);
		if (it.length !== 1 || !it[0].pre || it[0].body === null || !MARGINBOX.test(nocomments(it[0].pre)))
			throw domerr('SyntaxError', what + "Failed to parse the rule '" + str(t) + "'.");
		l.splice(k, 0, new CSSMarginRule(KEY, it[0], this));
		this._touch();
		return k;
	}
}

// ---- which rule a piece of a sheet is ----

// s at its commas, those in brackets and strings left
function topcommas(s) {
	const l = [];
	let depth = 0, from = 0, q = '';
	for (let i = 0; i < s.length; i++) {
		const c = s[i];
		if (c === '\\') i++;
		else if (q) { if (c === q) q = ''; }
		else if (c === '"' || c === "'") q = c;
		else if (c === '(' || c === '[' || c === '{') depth++;
		else if (c === ')' || c === ']' || c === '}') depth--;
		else if (c === ',' && depth === 0) { l.push(s.slice(from, i).trim()); from = i + 1; }
	}
	l.push(s.slice(from).trim());
	return l;
}

// @container's prelude: any of several, each a name, a condition or both,
// a condition (...) and name(...) with not, and, or (Conditional 5 §4)
function containerok(p) {
	let s = '', depth = 0, q = '';
	for (let i = 0; i < p.length; i++) {
		const c = p[i];
		if (q) {
			if (c === '\\') i++;
			else if (c === q) q = '';
			continue;
		}
		if (c === '"' || c === "'") { q = c; if (!depth) s += '"'; }
		else if (c === '(') { if (depth++ === 0) s += /[-\w]$/.test(s) ? '(' : ' ('; }
		else if (c === ')') depth--;
		else if (!depth) s += c;
	}
	return s.split(',').every((x) => {
		const t = x.replace(/([-\w]*)\(/g, ' ( ').trim().split(/\s+/);
		if (cssmatch('^ID$').test(t[0]) && !/^(not|and|or|none)$/i.test(t[0]) && !WIDEKEYS.test(t[0]) && t.length > 0) {
			t.shift();
			if (t.length === 0)
				return true;
		}
		return /^(not )?\($|^\((( and \()+|( or \()+)$/i.test(t.join(' '));
	});
}

// @scope's (Cascade 6 2.5.1): selectors, of elements
function scopeok(p) {
	for (const k of [0, 1]) {
		if (k === 1 && p !== '') {
			if (!/^to\s*\(/i.test(p))
				return false;
			p = p.replace(/^to\s*/i, '');
		}
		if (p[0] === '(') {
			const e = cssscan(p, 1, ')'), s = p.slice(1, e);
			if (e >= p.length || /::|:(?:before|after|first-line|first-letter)\b/i.test(s.replace(/"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'/g, '""')) || selectortext(s, '', k === 1 ? 2 : 1) === '')
				return false;
			p = p.slice(e + 1).trim();
		} else if (k === 1 && p !== '')
			return false;
	}
	return p === '' && CSSScopeRule;
}

const LAYERNAMES = cssmatch('^ID(?:\\.ID)*(?:\\s*,\\s*ID(?:\\.ID)*)*$');
const wellmade = {
	media: () => CSSMediaRule,
	supports: (p) => p !== '' && CSSSupportsRule,
	container: (p) => containerok(p) && CSSContainerRule,
	layer: (p, body) => body === null ? LAYERNAMES.test(p) && !p.split(/[.,]/).some((x) => WIDEKEYS.test(x.trim())) && CSSLayerStatementRule :
		(p === '' || LAYERNAMES.test(p) && !p.includes(',')) && !p.split('.').some((x) => WIDEKEYS.test(x.trim())) && CSSLayerBlockRule,
	scope: scopeok,
	'starting-style': (p) => p === '' && CSSStartingStyleRule,
	import: (p) => CSSImportRule,
	namespace: (p) => CSSNamespaceRule,
	'font-face': (p) => p === '' && CSSFontFaceRule,
	page: (p) => PAGESEL.test(p) && CSSPageRule,
	keyframes: (p) => FRAMESPRE.test('@keyframes ' + p) && !(WIDEKEYS.test(p) || /^none$/i.test(p)) && CSSKeyframesRule,
	'counter-style': (p) => cssmatch('^ID$').test(p) && !NOCOUNTER.test(p) && CSSCounterStyleRule,
	property: (p, body) => propertyrule(p, body) && CSSPropertyRule,
	'position-try': (p) => /^--/.test(p) && cssmatch('^ID$').test(p) && CSSPositionTryRule,
	function: (p) => N.computed(1, '\0fnprelude ' + p) !== '' && CSSFunctionRule,
	'font-palette-values': (p) => /^--/.test(p) && cssmatch('^ID$').test(p) && CSSFontPaletteValuesRule,
	'font-feature-values': (p) => p !== '' && CSSFontFeatureValuesRule,
	'view-transition': (p) => p === '' && CSSViewTransitionRule,
};
const STATEMENTS = new Set(['import', 'namespace', 'layer']);
const INSTYLE = new Set(['media', 'supports', 'container', 'layer', 'scope', 'starting-style']);

function propertyrule(p, body) {
	if (body === null || !/^--./.test(p) || !cssmatch('^ID$').test(p))
		return false;
	const m = rawdecls(nocomments(body)), syn = m.get('syntax'), inh = m.get('inherits'), v = m.get('initial-value');
	if (!syn || !inh || !cssmatch('^STR$').test(syn[0]) || !/^(true|false)$/i.test(inh[0]))
		return false;
	return N.computed(1, '\u0000regprop ' + nocomments(body)) === '1';
}

function newrule(it, on, nested) {
	if (it.decl !== undefined && infunction(on)) {
		const r = new CSSFunctionDeclarations(KEY, it, on);
		return r.style.length === 0 ? null : r;
	}
	if (infunction(on) && !/^@(?:media|supports|container)\b/i.test(it.pre))
		return null;
	if (it.decl !== undefined)
		return parsedecls(nocomments(it.decl)).size === 0 ? null : new CSSNestedDeclarations(KEY, it, on);
	const m = /^@(-webkit-)?([-\w]+)([^]*)$/.exec(it.pre);
	if (!m) {
		if (it.body === null || it.pre[0] === '@')
			return null;
		let n = 0, sheet = on;
		if (on instanceof CSSRule)
			(n = on instanceof CSSStyleRule ? 1 : on instanceof CSSScopeRule ? 2 : on._nest(), sheet = on.parentStyleSheet);
		return selectortext(it.pre, sheet ? sheet._nsrules() : '', n) === '' ? null : new CSSStyleRule(KEY, it, on);
	}
	const name = lower(m[2]);
	if (m[1] && name !== 'keyframes' || STATEMENTS.has(name) ? it.body !== null && name !== 'layer' : it.body === null)
		return null;
	const inside = on instanceof CSSRule;
	if (inside && (name === 'import' || name === 'namespace'))
		return null;
	if (nested && !INSTYLE.has(name) && (on instanceof CSSStyleRule || !(on instanceof CSSRule) || on._nest() === 1) || it.body === null && nested)
		return null;
	const f = wellmade[name], C = f && f(nocomments(m[3]).trim(), it.body);
	return C ? new C(KEY, it, on) : null;
}

// the one rule text is, for insertRule
function parserule(text, on, nested, what) {
	const l = cssitems(text, nested), bad = () => domerr('SyntaxError', what + "Failed to parse the rule '" + text + "'.");
	if (!l.junk && l.length === 1 && l[0].decl === undefined) {
		const inside = on instanceof CSSRule;
		if (inside && /^@(import|namespace)\b/i.test(l[0].pre))
			throw domerr('HierarchyRequestError', what + 'the new rule cannot be inserted here.');
		const r = newrule(l[0], on, nested);
		if (r)
			return r;
		if (inside && nested && /^@/.test(l[0].pre) && newrule(l[0], on.parentStyleSheet, false))	// (one for the top level)
			throw domerr('HierarchyRequestError', what + 'the new rule cannot be inserted here.');
	}
	if (nested) {
		// (declarations alone are a rule of their own)
		const d = l.filter((it) => it.decl !== undefined);
		if (d.length === 1 && l.length === 1) {
			const r = newrule(d[0], on, true);
			if (r)
				return r;
		}
	}
	throw bad();
}

// ---- sheets ----

class StyleSheet {
	constructor(key = null) {
		if (key !== KEY)
			throw new TypeError('Illegal constructor');
	}
	get type() { return 'text/css'; }
	get href() { return this._by ? this._href : this._owner && N.name(this._owner) === 'link' ? resolve(N.attr(this._owner, 'href') || '') : null; }
	get ownerNode() { return this._owner ? wrap(this._owner) : null; }
	get parentStyleSheet() { return this._by ? this._by.parentStyleSheet : null; }
	get title() { return (this._owner ? N.attr(this._owner, 'title') : this._title) || null; }
	get media() {
		if (this._by)
			return this._by.media;
		if (!this._ml)
			keep(this, {_ml: new MediaList(KEY, () => this._owner ? N.attr(this._owner, 'media') || '' : this._media, (t) => {
				if (this._owner)
					setattr(this._owner, 'media', t);
				else {
					this._media = t;
					this._write();
				}
			})});
		return this._ml;
	}
	set media(v) { this.media.mediaText = v; }
	get disabled() {
		const i = this._owner;
		if (!i)
			return this._disabled;
		// (an alternate, or one of a set that is not the preferred one, does not
		// apply, and is not said to be disabled: as Chromium has it)
		return N.attr(i, '\0off') !== null;
	}
	set disabled(v) {
		this._disabled = !!v;
		// an element's sheet: what the engine reads beside its text
		if (this._owner) {
			if (this._disabled)
				N.setattr(this._owner, '\0off', '');
			else {
				N.delattr(this._owner, '\0off');
				if (N.attr(this._owner, '\0enabled') === null)
					N.setattr(this._owner, '\0enabled', '');
			}
		} else
			for (const r of ADOPTERS.get(this) || [])
				pushadopted(r);
	}
	get [Symbol.toStringTag]() { return this.constructor.name; }
}

// the address u as the sheet sh says it
function underbase(u, sh) {
	if (!sh || !sh._base)
		return resolve(u);
	try { return new URL(u, new URL(sh._base, document.baseURI)).href; } catch (x) { return null; }
}

class CSSStyleSheet extends StyleSheet {
	constructor(opts = {}) {
		super(KEY);
		opts = opts || {};
		const m = opts.media;
		hidden(this, {_owner: 0, _rules: [], _text: null, _dirty: false, _disabled: !!opts.disabled, _constructed: true, _replacing: false, _by: null, _href: null,
			_media: m === undefined ? '' : m instanceof MediaList ? m.mediaText : mediatext(str(m)), _base: opts.baseURL === undefined ? null : str(opts.baseURL), _at: -1, _doc: (running() || {doc: document}).doc});
		if (this._base !== null)
			try {
				new URL(this._base, document.baseURI);
			} catch (x) {
				throw domerr('NotAllowedError', "Failed to construct 'CSSStyleSheet': Constructed style sheets must have a valid base URL");
			}
	}
	_load() {
		if (!this._owner && !this._by || this._dirty)	// (they are the sheet until they are written)
			return this._rules;
		const g = N.gen();
		if (g === this._at)
			return this._rules;
		this._at = g;
		const t = this._from();
		if (t !== this._text) {
			this._text = t;
			for (const r of this._rules)
				r._gone();
			this._rules = this._parse(t);
		}
		return this._rules;
	}
	_from() {
		if (this._by) {	// (an @import's: as it came, and what a script makes of it styles nothing)
			if (this._said === undefined && !this._edited) {
				const t = this._href === null ? '' : N.computed(1, '\0importtext ' + this._href);
				if (t !== '')
					hidden(this, {_said: t.slice(1), _base: this._href});
			}
			return this._edited ? this._text : this._said === undefined ? '' : this._said;
		}
		const i = this._owner;
		if (N.name(i) !== 'link')
			return N.attr(i, '\0css') ?? N.textof(i);	// (its rules are the sheet, once a script has changed them)
		const u = N.attr(i, 'href'), own = N.attr(i, '\0css');
		if (own !== null && this._of === u)
			return this._text;	// (its rules are the sheet)
		if (own !== null)	// (another sheet's, that it linked before)
			N.delattr(i, '\0css');
		if (this._of !== u || this._said === undefined) {
			const t = N.computed(i, '\0sheettext');
			if (t === '')
				return '';
			hidden(this, {_of: u, _said: t.slice(1), _base: resolve(u)});
		}
		return this._said;
	}
	// text's rules, those that are where they may be
	_parse(t) {
		const l = [];
		let stage = 0;	// 0 @import may come yet, 1 @namespace, 2 neither
		hidden(this, {_nst: ''});
		for (const it of cssitems(t, false)) {
			const at = /^@(import|namespace|layer|charset)\b/i.exec(it.pre), k = at && lower(at[1]);
			if (k === 'import' && stage > 0 || k === 'namespace' && stage > 1)
				continue;
			const r = newrule(it, this, false);
			if (!r || k === 'import' && !importof(nocomments(it.pre).trim()) || k === 'namespace' && !NAMESPACEPRE.test(nocomments(it.pre).trim()))
				continue;
			if (k === 'namespace') {
				(stage = 1, this._nst += it.t);
			} else if (k !== 'import' && !(r instanceof CSSLayerStatementRule && stage === 0))
				stage = 2;
			l.push(r);
		}
		return l;
	}
	_nsrules() { return this._nst || ''; }
	_renamed() { hidden(this, {_nst: this._rules.filter((r) => r instanceof CSSNamespaceRule).map((r) => r._src()).join('')}); }
	_write() {
		if (this._by)
			hidden(this, {_edited: true});
		if (!this._owner) {
			// a constructed sheet: to those that adopted it again
			for (const r of ADOPTERS.get(this) || [])
				pushadopted(r);
			return;
		}
		if (!this._dirty) {
			this._dirty = true;
			DIRTYSHEETS.add(this);
			if (DIRTYSHEETS.size === 1)
				queueMicrotask(flushsheets);
		}
	}
	_flush() {
		this._dirty = false;
		if (!this._owner)
			return;
		const t = this._rules.map((r) => r._src()).join('\n');
		this._text = t;
		N.setattr(this._owner, '\0css', N.name(this._owner) === 'link' ? based(this, t) : t);
	}
	_may(what) {
		if (this._owner && N.name(this._owner) === 'link') {	// (another origin's, or not here)
			this._from();
			if (this._of !== N.attr(this._owner, 'href'))
				throw domerr('SecurityError', what + ': Cannot access rules');
		}
	}
	get cssRules() {
		this._may("Failed to read the 'cssRules' property from 'CSSStyleSheet'");
		if (!this._list)
			keep(this, {_list: new CSSRuleList(KEY, () => this._load())});
		return this._list;
	}
	get rules() { return this.cssRules; }
	get ownerRule() { return this._by; }
	insertRule(rule, index = 0) {
		const what = "Failed to execute 'insertRule' on 'CSSStyleSheet': ";
		if (arguments.length === 0)
			throw new TypeError(what + '1 argument required, but only 0 present.');
		this._may("Failed to execute 'insertRule' on 'CSSStyleSheet'");
		if (this._replacing)
			throw domerr('NotAllowedError', what + "Can't modify rules while the sheet is being replaced.");
		const rules = this._load();
		index = index >>> 0;
		if (index > rules.length)
			throw domerr('IndexSizeError', what + 'The index provided (' + index + ') is larger than the maximum index (' + rules.length + ').');
		const r = parserule(str(rule), this, false, what);
		const imp = r instanceof CSSImportRule, ns = r instanceof CSSNamespaceRule;
		if (imp && (this._constructed || !importof(nocomments(r._pre).trim())) || ns && !NAMESPACEPRE.test(nocomments(r._pre).trim()))
			throw domerr('SyntaxError', what + (imp && this._constructed ? "Can't insert @import rules into a constructed stylesheet." : "Failed to parse the rule '" + str(rule) + "'."));
		// @import before all else but @layer statements, @namespace after it
		const first = (x) => x instanceof CSSImportRule || x instanceof CSSLayerStatementRule;
		if (imp ? !rules.slice(0, index).every(first) :
		    ns ? !rules.slice(0, index).every((x) => first(x) || x instanceof CSSNamespaceRule) || rules.slice(index).some((x) => x instanceof CSSImportRule) :
		    !(r instanceof CSSLayerStatementRule) && rules.slice(index).some((x) => x instanceof CSSImportRule || x instanceof CSSNamespaceRule))
			throw domerr('HierarchyRequestError', what + 'Failed to insert the rule.');
		if (ns && rules.some((x) => !first(x) && !(x instanceof CSSNamespaceRule)))
			throw domerr('InvalidStateError', what + 'Failed to insert the rule');
		rules.splice(index, 0, r);
		if (ns)
			this._renamed();
		this._write();
		return index;
	}
	deleteRule(index) {
		const what = "Failed to execute 'deleteRule' on 'CSSStyleSheet': ";
		if (arguments.length === 0)
			throw new TypeError(what + '1 argument required, but only 0 present.');
		this._may("Failed to execute 'deleteRule' on 'CSSStyleSheet'");
		if (this._replacing)
			throw domerr('NotAllowedError', what + "Can't modify rules while the sheet is being replaced.");
		const rules = this._load();
		index = index >>> 0;
		if (index >= rules.length)
			throw domerr('IndexSizeError', what + 'The index provided (' + index + ') is larger than the maximum index (' + (rules.length - 1) + ').');
		const ns = rules[index] instanceof CSSNamespaceRule;
		if (ns && rules.some((x) => !(x instanceof CSSNamespaceRule || x instanceof CSSImportRule || x instanceof CSSLayerStatementRule)))
			throw domerr('InvalidStateError', what + 'Failed to delete rule');
		rules.splice(index, 1)[0]._gone();
		if (ns)
			this._renamed();
		this._write();
	}
	addRule(sel = 'undefined', style = 'undefined', index) {
		this.insertRule(str(sel) + ' { ' + str(style) + ' }', index === undefined ? this._load().length : index);
		return -1;
	}
	removeRule(index = 0) { this.deleteRule(index); }
	_replace(text) {
		for (const r of this._rules)
			r._gone();
		this._rules = this._parse(text).filter((r) => !(r instanceof CSSImportRule));
		this._write();
	}
	replaceSync(text) {
		if (!this._constructed || this._replacing)
			throw domerr('NotAllowedError', "Failed to execute 'replaceSync' on 'CSSStyleSheet': Can't call replaceSync on non-constructed CSSStyleSheets.");
		this._replace(str(text));
	}
	replace(text) {
		if (!this._constructed || this._replacing)
			return Promise.reject(domerr('NotAllowedError', "Failed to execute 'replace' on 'CSSStyleSheet': Can't call replace on non-constructed CSSStyleSheets."));
		try { text = str(text); } catch (x) { return Promise.reject(x); }
		this._replacing = true;
		return Promise.resolve().then(() => {
			this._replacing = false;
			this._replace(text);
			return this;
		});
	}
}
