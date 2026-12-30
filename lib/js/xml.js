// Whether text is well-formed XML with its namespaces declared (XML 1.0,
// Namespaces in XML), which the parser of pages (html.b's parsexml)
// does not ask: it makes what it can of anything.  Put into dom.js.

const XMLNAMESTART = ':A-Z_a-z\\u00c0-\\u00d6\\u00d8-\\u00f6\\u00f8-\\u02ff\\u0370-\\u037d\\u037f-\\u1fff\\u200c\\u200d\\u2070-\\u218f\\u2c00-\\u2fef\\u3001-\\ud7ff\\ud800-\\udb7f\\udc00-\\udfff\\uf900-\\ufdcf\\ufdf0-\\ufffd';
const XMLNAME = `[${XMLNAMESTART}][-.0-9\\u00b7\\u0300-\\u036f\\u203f\\u2040${XMLNAMESTART}]*`;
let xmlres = null;	// (made when XML is first read)
const xmlre = () => xmlres || (xmlres = {
	text: /[^<&]+/y,
	ref: new RegExp(`&(?:#(\\d+)|#x([0-9a-fA-F]+)|(${XMLNAME}));`, 'y'),
	pi: new RegExp(`<\\?(${XMLNAME})(?=[ \\t\\r\\n]|\\?>)`, 'y'),
	decl: /<\?xml[ \t\r\n]+version[ \t\r\n]*=[ \t\r\n]*(?:"1\.\d+"|'1\.\d+')(?:[ \t\r\n]+encoding[ \t\r\n]*=[ \t\r\n]*(?:"[A-Za-z][-\w.]*"|'[A-Za-z][-\w.]*'))?(?:[ \t\r\n]+standalone[ \t\r\n]*=[ \t\r\n]*(?:"(?:yes|no)"|'(?:yes|no)'))?[ \t\r\n]*\?>/y,
	end: new RegExp(`</(${XMLNAME})[ \\t\\r\\n]*>`, 'y'),
	start: new RegExp(`<(${XMLNAME})`, 'y'),
	attr: new RegExp(`[ \\t\\r\\n]+(${XMLNAME})[ \\t\\r\\n]*=[ \\t\\r\\n]*(?:"([^<"]*)"|'([^<']*)')`, 'y'),
	close: /[ \t\r\n]*(\/?)>/y,
	doctype: new RegExp(`<!DOCTYPE[ \\t\\r\\n]+(${XMLNAME})(?:[ \\t\\r\\n]+(?:SYSTEM[ \\t\\r\\n]+(?:"[^"]*"|'[^']*')|PUBLIC[ \\t\\r\\n]+("[-\\w \\r\\n'()+,./:=?;!*#@$%]*"|'[-\\w \\r\\n()+,./:=?;!*#@$%]*')[ \\t\\r\\n]+(?:"[^"]*"|'[^']*')))?[ \\t\\r\\n]*(\\[)?`, 'y'),
	entity: new RegExp(`<!ENTITY[ \\t\\r\\n]+(${XMLNAME})[ \\t\\r\\n]+(?:"([^"]*)"|'([^']*)'|(?:SYSTEM|PUBLIC)[^>]*)[ \\t\\r\\n]*>`, 'y'),
	bad: /[\0-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]/,
	space: /[ \t\r\n]*/y,
});
// the document types whose entities are HTML's
const XHTMLIDS = /^-\/\/(W3C\/\/DTD (XHTML (1\.0 (Strict|Transitional|Frameset)|1\.1|Basic 1\.\d|1\.1 plus MathML 2\.0( plus SVG 1\.1)?)|MathML 2\.0)|WAPFORUM\/\/DTD XHTML Mobile 1\.\d)\/\/EN$/;

// what is wrong with s: [what, where], or null; bind: the prefixes bound
// about it (a fragment's), or none for a whole document
function xmlfault(s, bind = null) {
	const re = xmlre(), n = s.length, at = (r, i) => { r.lastIndex = i; return r.exec(s); };
	let i = 0, html = false, fault = null;
	const no = (what, where = i) => { fault = [what, where]; return false; };
	const ents = new Set(['amp', 'lt', 'gt', 'quot', 'apos']);
	const stack = [], scopes = [bind || new Map([['xml', XMLNS]])];
	let rooted = !!bind, typed = !!bind;
	const refok = (m, where) => {
		if (m[3] !== undefined)
			return ents.has(m[3]) || html && N.bytes('entity', m[3]) || no(`Entity '${m[3]}' not defined`, where);
		const c = m[1] !== undefined ? parseInt(m[1], 10) : parseInt(m[2], 16);
		return c === 9 || c === 10 || c === 13 || c >= 32 && c < 0xd800 || c >= 0xe000 && c < 0xfffe || c >= 0x10000 && c <= 0x10ffff || no('xmlParseCharRef: invalid xmlChar value ' + c, where);
	};
	const refsok = (v, where) => {
		for (let k = v.indexOf('&'); k >= 0; k = v.indexOf('&', k + 1)) {
			const m = at(re.ref, where + k);
			if (!m)
				return no('xmlParseEntityRef: no name', where + k);
			if (!refok(m, where + k))
				return false;
		}
		return true;
	};
	const qname = (q, what) => {	// [prefix, local], or null
		const k = q.indexOf(':');
		if (k < 0)
			return ['', q];
		if (k === 0 || k === q.length - 1 || q.indexOf(':', k + 1) >= 0 || !at2(q.slice(k + 1)))
			return no(`Failed to parse QName '${q}'`) || null;
		return [q.slice(0, k), q.slice(k + 1)];
	};
	const at2 = (t) => !/^[-.0-9\u00b7\u0300-\u036f\u203f\u2040]/.test(t);
	const step = () => {
		const c = s.charCodeAt(i);
		if (c !== 60) {
			if (!stack.length && !bind) {
				const e = at(re.space, i)[0].length;
				if (!e || c === 38)
					return no(rooted ? 'Extra content at the end of the document' : "Start tag expected, '<' not found");
				i += e;
				return true;
			}
			if (c === 38) {
				const m = at(re.ref, i);
				if (!m)
					return no('xmlParseEntityRef: no name');
				if (!refok(m, i))
					return false;
				i = re.ref.lastIndex;
				return true;
			}
			const t = at(re.text, i)[0], k = t.indexOf(']]>');
			if (k >= 0)
				return no("Sequence ']]>' not allowed in content", i + k);
			i += t.length;
			return true;
		}
		const c2 = s.charCodeAt(i + 1);
		if (c2 === 33) {
			if (s.startsWith('<!--', i)) {
				const e = s.indexOf('--', i + 4);
				if (e < 0 || s[e + 2] !== '>')
					return no(e < 0 ? 'Comment not terminated' : "Double hyphen within comment", e < 0 ? i : e);
				i = e + 3;
				return true;
			}
			if (s.startsWith('<![CDATA[', i)) {
				if (!stack.length && !bind)
					return no("Start tag expected, '<' not found");
				const e = s.indexOf(']]>', i + 9);
				if (e < 0)
					return no('CData section not finished');
				i = e + 3;
				return true;
			}
			const m = typed || rooted ? null : at(re.doctype, i);
			if (!m)
				return no('StartTag: invalid element name');
			typed = true;
			html = m[2] !== undefined && XHTMLIDS.test(m[2].slice(1, -1).replace(/[ \r\n]+/g, ' '));
			i = re.doctype.lastIndex;
			if (m[3]) {
				for (;;) {
					i += at(re.space, i)[0].length;
					if (i >= n)
						return no('internal error: xmlParseInternalSubset: error detected in Markup declaration');
					if (s[i] === ']') {
						i++;
						break;
					}
					const e = at(re.entity, i);
					if (e) {
						ents.add(e[1]);
						i = re.entity.lastIndex;
					} else if (s.startsWith('<!--', i)) {
						const k = s.indexOf('-->', i + 4);
						if (k < 0)
							return no('Comment not terminated');
						i = k + 3;
					} else if (s.startsWith('<?', i)) {
						const k = s.indexOf('?>', i);
						if (k < 0)
							return no('PI not finished');
						i = k + 2;
					} else if (s.startsWith('<!', i)) {
						const d = /<!(?:ELEMENT|ATTLIST|NOTATION|ENTITY)(?:"[^"]*"|'[^']*'|[^"'>])*>/y;
						d.lastIndex = i;
						if (!d.test(s))
							return no('internal error: xmlParseInternalSubset: error detected in Markup declaration');
						i = d.lastIndex;
					} else if (s[i] === '%') {
						const k = s.indexOf(';', i);
						if (k < 0)
							return no('PEReference: expecting \';\'');
						i = k + 1;
					} else
						return no('internal error: xmlParseInternalSubset: error detected in Markup declaration');
				}
				i += at(re.space, i)[0].length;
			}
			if (s[i] !== '>')
				return no("DOCTYPE improperly terminated");
			i++;
			return true;
		}
		if (c2 === 63) {
			const m = at(re.pi, i);
			if (!m)
				return no('xmlParsePI : no target name');
			if (lowascii(m[1]) === 'xml') {
				if (i !== 0 || m[1] !== 'xml')
					return no('XML declaration allowed only at the start of the document');
				if (!at(re.decl, 0))
					return no('parsing XML declaration: \'?>\' expected');
				i = re.decl.lastIndex;
				return true;
			}
			if (m[1].includes(':'))
				return no(`colons are forbidden from PI names '${m[1]}'`);
			const e = s.indexOf('?>', i);
			if (e < 0)
				return no('PI ' + m[1] + ' never end ...');
			i = e + 2;
			return true;
		}
		if (c2 === 47) {
			const m = at(re.end, i), open = stack[stack.length - 1];
			if (!m || open === undefined || m[1] !== open)
				return no(open === undefined ? 'Extra content at the end of the document' : `Opening and ending tag mismatch: ${open} and ${m ? m[1] : ''}`);
			stack.pop();
			scopes.pop();
			i = re.end.lastIndex;
			return true;
		}
		if (!stack.length && rooted && !bind)
			return no('Extra content at the end of the document');
		const m = at(re.start, i), from = i;
		if (!m)
			return no('StartTag: invalid element name');
		let j = re.start.lastIndex, scope = scopes[scopes.length - 1], fresh = false;
		const l = [], names = new Set();
		for (;;) {
			const a = at(re.attr, j);
			if (!a)
				break;
			const v = a[2] ?? a[3], vat = re.attr.lastIndex - 1 - v.length;
			if (names.has(a[1]))
				return no(`Attribute ${a[1]} redefined`, j);
			names.add(a[1]);
			if (!refsok(v, vat))
				return false;
			j = re.attr.lastIndex;
			if (a[1] === 'xmlns' || a[1].startsWith('xmlns:')) {
				const p = a[1].slice(6);
				if (a[1] !== 'xmlns' && (p === '' || p === 'xmlns' || v === '' || (p === 'xml') !== (v === XMLNS) || v === XMLNSNS || p.includes(':') || !at2(p)))
					return no(`xmlns:${p}: this prefix cannot be bound so`, from);
				if (a[1] === 'xmlns' && (v === XMLNS || v === XMLNSNS))
					return no('reuse of the xmlns namespace name is forbidden', from);
				if (!fresh)
					(scope = new Map(scope), fresh = true);
				scope.set(p, v);
			} else
				l.push(a[1]);
		}
		const e = at(re.close, j);
		if (!e)
			return no(/^[ \t\r\n]*$/.test(s.slice(j, j + 1)) && j < n ? 'attributes construct error' : `Couldn't find end of Start Tag ${m[1]}`, j);
		const q = qname(m[1]);
		if (!q)
			return false;
		if (q[0] && (q[0] === 'xmlns' || !scope.has(q[0])))
			return no(`Namespace prefix ${q[0]} on ${q[1]} is not defined`, from);
		const seen = new Set();
		for (const a of l) {
			const aq = qname(a);
			if (!aq)
				return false;
			if (!aq[0])
				continue;
			if (!scope.has(aq[0]))
				return no(`Namespace prefix ${aq[0]} for ${aq[1]} on ${q[1]} is not defined`, from);
			const full = scope.get(aq[0]) + ' ' + aq[1];
			if (seen.has(full))
				return no(`Namespaced Attribute ${aq[1]} in '${scope.get(aq[0])}' redefined`, from);
			seen.add(full);
		}
		i = re.close.lastIndex;
		rooted = true;
		if (!e[1]) {
			stack.push(m[1]);
			scopes.push(scope);
		}
		return true;
	};
	const bad = re.bad.exec(s);
	while (i < n && step())
		;
	if (!fault && stack.length)
		no(`Premature end of data in tag ${stack[stack.length - 1]}`, n);
	else if (!fault && !rooted)
		no(n ? "Start tag expected, '<' not found" : 'Document is empty', n);
	if (bad && (!fault || bad.index < fault[1]))
		fault = ['PCDATA invalid Char value ' + s.charCodeAt(bad.index), bad.index];
	return fault;
}

// s as an XML document's nodes: [its number, its quirks]; what is no
// document has what could be read and a parsererror, as Chromium's has
function parsexmldoc(s) {
	s = s.replace(/\r\n?/g, '\n').toWellFormed();
	const wrong = xmlfault(s);
	const [i, quirks] = N.parsedoc(wrong ? s.slice(0, wrong[1]) : s, true);
	prefixed(i);
	if (wrong) {
		const before = s.slice(0, wrong[1]).split('\n'), html = (name, ...kids) => { const e = N.create(ELEMENT, name, 0); for (const k of kids) N.insert(e, k, 0); return e; };
		const text = (t) => { const e = N.create(TEXT, '', 0); N.setdata(e, t); return e; };
		const why = html('div', text(`error on line ${before.length} at column ${before[before.length - 1].length + 1}: ${wrong[0]}\n`));
		N.setattr(why, 'style', 'font-family:monospace;font-size:12px');
		const e = html('parsererror', html('h3', text('This page contains the following errors:')), why, html('h3', text('Below is a rendering of the page up to the first error.')));
		N.setattr(e, 'style', 'display: block; white-space: pre; border: 2px solid #c77; padding: 0 1em 0 1em; margin: 1em; background-color: #fdd; color: black');
		let root = N.children(i, true)[0] || 0;
		if (!root) {
			root = html('html', html('body', e));
			N.insert(i, root, 0);
		} else {
			if (N.ns(root) === 0 && N.name(root) === 'html')
				root = N.children(root, true).find((c) => N.name(c) === 'body') || root;
			N.insert(root, e, N.first(root));
		}
	}
	return [i, quirks];
}
// the prefixes the parser met, by element
function prefixed(top) {
	for (const e of N.descendants(top, 'name', '*')) {
		const p = N.attr(e, '\0prefix');
		if (p !== null)
			(PREFIXES.set(e, p), N.delattr(e, '\0prefix'));
	}
}

// s as what an element of an XML document holds (the XML fragment parsing
// algorithm, HTML 14.4)
function fragxml(s, ctx) {
	s = s.replace(/\r\n?/g, '\n').toWellFormed();
	const bind = new Map([['xml', XMLNS]]);
	for (let i = ctx; i; i = N.parent(i) || (isnode(wrap(i)._host) ? idof(wrap(i)._host) : 0)) {
		if (N.kind(i) !== ELEMENT)
			continue;
		const w = wrap(i), p = w.prefix || '';
		for (const a of w.attributes)
			if (a.namespaceURI === XMLNSNS && !bind.has(a.prefix ? a.localName : ''))
				bind.set(a.prefix ? a.localName : '', a.value);
		if (!bind.has(p))
			bind.set(p, w.namespaceURI || '');
	}
	const wrong = xmlfault(s, bind);
	if (wrong)
		throw domerr('SyntaxError', 'The provided markup is invalid XML, and therefore cannot be inserted into an XML document.');
	const [doc] = N.parsedoc('<x' + [...bind].filter(([p]) => p !== 'xml').map(([p, u]) => ` ${p ? 'xmlns:' + p : 'xmlns'}="${xmlattresc(u)}"`).join('') + '>' + s + '</x>', true);
	const nodes = N.children(N.children(doc, true)[0], false);
	prefixed(doc);
	for (const n of nodes)
		N.remove(n);
	started(nodes);
	return nodes;
}
