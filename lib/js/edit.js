// execCommand and what goes with it (the "execCommand" draft of the W3C
// Editing group): commands on what is selected in something edited.  The
// names follow the draft's.  All of it is made when first asked for.
// Put into dom.js.

let EDITCMDS = null, DESIGNMODE = false;	// (some document is in design mode)
let EDITED = document;	// the document whose commands these are now (inframe)
const editcmds = () => EDITCMDS || (EDITCMDS = makeediting());
function editcall(d, how, a, n) {	// (a document no window shows has no commands)
	strictly(d, Document);
	opneeds(how, 'Document', n, a.length);
	const c = str(a[0]);
	if (!(d instanceof HTMLDocument || d.contentType === 'application/xhtml+xml'))
		throw domerr('InvalidStateError', `Failed to execute '${how}' on 'Document': ${how} is only supported on HTML documents.`);
	return idof(d) === 1 || d._frame ? lowascii(c) : null;
}

// ---- what is undone ----

// Each command and each thing typed is kept as the changes it made to the
// tree, so that taking it back leaves the page's nodes the ones they were.
const UNDO = [], REDO = [];	// {host, back(), again()}
function undoable(e) {
	REDO.length = 0;
	if (UNDO.push(e) > 100)
		UNDO.shift();
}
const lastundo = (l, host) => { const e = l[l.length - 1]; return e && e.host === host && e.good() ? e : null; };
function rework(l, host) {	// one of l taken back, or done again; false: there is none
	const e = lastundo(l, host);
	if (!e)
		return false;
	l.pop();
	(l === UNDO ? REDO : UNDO).push(e);
	e.turn(l === UNDO);
	return true;
}
function keepundo(host, f) {	// f's changes to what is in host
	const h = idof(host), mo = new MutationObserver(() => 0), sel = () => SELECTION.rangeCount ? SELECTION.getRangeAt(0)._points() : null;
	mo.observe(host, {childList: true, subtree: true, characterData: true, characterDataOldValue: true, attributes: true, attributeOldValue: true});
	const was = sel();
	let r;
	try {
		r = f();
	} finally {
		const recs = mo.takeRecords(), now = sel();
		mo.disconnect();
		if (recs.length && recs.length < 5000) {
			// (what each text and attribute became: what the next change of it found, or what it is)
			const next = new Map(), key = (x) => x.type === 'attributes' ? (x.attributeNamespace || '') + ' ' + x.attributeName : '';
			for (const x of recs.slice().reverse())
				if (x.type !== 'childList') {
					let m = next.get(x.target);
					if (!m)
						next.set(x.target, m = new Map());
					const k = key(x);
					x._became = m.has(k) ? m.get(k) : x.type === 'attributes' ? x.target.getAttributeNS(x.attributeNamespace, x.attributeName) : x.target.data;
					m.set(k, x.oldValue);
				}
			const put = (x, v) => x.type === 'characterData' ? x.target.data = v : v === null ? x.target.removeAttributeNS(x.attributeNamespace, x.attributeName) : x.target.setAttributeNS(x.attributeNamespace, x.attributeName, v);
			const swap = (x, out, put) => {
				for (const n of out)
					if (n.parentNode === x.target)
						x.target.removeChild(n);
				for (const n of put)
					x.target.insertBefore(n, x.nextSibling && x.nextSibling.parentNode === x.target ? x.nextSibling : null);
			};
			undoable({host: h, good: () => indocument(h), turn(back) {
				for (const x of back ? recs.slice().reverse() : recs)
					if (x.type === 'childList')
						back ? swap(x, x.addedNodes, x.removedNodes) : swap(x, x.removedNodes, x.addedNodes);
					else
						put(x, back ? x.oldValue : x._became);
				const p = back ? was : now;
				if (p && indocument(p[0]) && indocument(p[2]) && p[1] <= pointlen(p[0]) && p[3] <= pointlen(p[2]))
					SELECTION.setBaseAndExtent(wrap(p[0]), p[1], wrap(p[2]), p[3]);
			}});
		}
	}
	return r;
}
const FIELDSETS = new Map();	// how often a script has set a field's value
let putting = false;
function fieldset(i) {
	if (!putting)
		FIELDSETS.set(i, (FIELDSETS.get(i) || 0) + 1);
}
function keepfield(i, f) {
	const state = () => [rawvalue(i), ...fieldsel(i)], a = state(), r = f(), b = state();
	if (a[0] !== b[0])
		undoable({host: i, good() { return rawvalue(i) === this.is && this.set === FIELDSETS.get(i); }, is: b[0], set: FIELDSETS.get(i), turn(back) {
			const [v, s, e, d] = back ? a : b;
			putraw(i, v);
			this.is = rawvalue(i);
			ctlsel.set(i, [s, e, d]);
			showctlsel();
		}});
	return r;
}

// ---- the clipboard ----

// What the page itself has cut or copied: not the user's own, which it is
// neither given nor let write.
let CLIP = null;	// a store of a DataTransfer's
function clipevent(type, at, store, mode) {
	store.mode = mode;
	const go = dispatch(at, trusted(new ClipboardEvent(type, {bubbles: true, cancelable: true, composed: true, clipboardData: new DataTransfer(KEY, store)})));
	store.mode = 'gone';
	return go;
}
const cliptext = (type) => { const x = CLIP && CLIP.items.find((x) => x.kind === 'string' && x.type === type); return x ? x.data : null; };
// a field's or the selection's, by the command c: cut, copy or paste
function clipcommand(c, field, host, plain) {	// (plain: without what it is styled by; undefined for a command's, which no beforeinput tells of)
	const r = SELECTION.rangeCount ? SELECTION.getRangeAt(0) : null;
	const at = field ? wrap(field) : r ? r.startContainer.nodeType === 1 ? r.startContainer : r.startContainer.parentElement || EDITED.body : EDITED.body || EDITED.documentElement;
	const [s, e] = field ? fieldsel(field) : [0, 0], secret = field && lowertype(field) === 'password' && !istextarea(field);
	if (c === 'paste') {
		const st = dragstore();
		st.items = CLIP ? CLIP.items.filter((x) => !plain || x.kind === 'string' && x.type === 'text/plain') : [];
		if (!clipevent('paste', at, st, 'ro'))
			return true;
		const t = cliptext('text/plain'), h = plain ? null : cliptext('text/html');
		if (field) {
			if (!canedit(field) || t === null)
				return false;
			keepfield(field, () => fieldedit(field, 'insertFromPaste', istextarea(field) ? t : t.replace(/[\r\n]+/g, ''), s, e, plain === undefined));
			return true;
		}
		return !!host && (h !== null || t !== null) && editcmds().paste(t, h, st, plain !== undefined);
	}
	const some = field ? s !== e && !secret : !!r && !r.collapsed, st = dragstore();
	const can = some && (c === 'copy' || (field ? canedit(field) : !!host));
	if (!clipevent(c, at, st, 'rw')) {	// (what it put there is what is copied)
		CLIP = st;
		return true;
	}
	if (!can)
		return false;
	st.items = [];
	if (field)
		st.items.push({kind: 'string', type: 'text/plain', data: rawvalue(field).slice(s, e)});
	else {
		const d = htmlel('div');
		d.append(r.cloneContents());
		wrapcopied(d, r.commonAncestorContainer, host);
		st.items.push({kind: 'string', type: 'text/plain', data: SELECTION.toString()}, {kind: 'string', type: 'text/html', data: d.innerHTML});
	}
	CLIP = st;
	if (c === 'cut')
		field ? keepfield(field, () => fieldedit(field, 'deleteByCut', null, s, e, true)) : editcmds().cut();
	return true;
}

// what is copied is still bold, a link or a formula's where it goes: d has
// the elements round n that it is so by, up to the block they are in
function wrapcopied(d, n, host) {
	for (let e = n.nodeType === 1 ? n : n.parentElement; e && e !== host; e = e.parentElement) {
		if (e.namespaceURI === HTMLNS && !INLINES.has(e.localName))
			break;
		const w = e.cloneNode(false);
		w.append(...d.childNodes);
		d.append(w);
	}
	// (blanks between a formula's elements are no part of it)
	for (const m of d.querySelectorAll('math, math *'))
		if (m.namespaceURI !== HTMLNS && !/^(mi|mn|mo|ms|mtext|annotation|annotation-xml)$/.test(m.localName))
			for (const c of [...m.childNodes])
				if (c.nodeType === 3 && !/[^ \t\n\f\r]/.test(c.data))
					c.remove();
}
const INLINES = new Set(['a', 'abbr', 'acronym', 'b', 'bdi', 'bdo', 'big', 'cite', 'code', 'del', 'dfn', 'em', 'font', 'i', 'ins', 'kbd', 'mark', 'q', 's', 'samp', 'small', 'span',
	'strike', 'strong', 'sub', 'sup', 'tt', 'u', 'var']);

// ---- commands to a text field ----

const FIELDCMDS = new Set(['cut', 'copy', 'paste', 'delete', 'forwarddelete', 'inserttext', 'inserthtml', 'insertparagraph', 'insertlinebreak', 'selectall', 'undo', 'redo']);
const infield = () => focused && showndoc(focused) === idof(EDITED) && istextfield(focused) ? focused : 0;
function fieldcan(i, c) {
	const [s, e] = fieldsel(i), ed = canedit(i), secret = !istextarea(i) && lowertype(i) === 'password';
	switch (c) {
	case 'cut':	return ed && s !== e && !secret;
	case 'copy':	return s !== e && !secret;
	case 'selectall':	return true;
	case 'undo':	return !!lastundo(UNDO, i);
	case 'redo':	return !!lastundo(REDO, i);
	case 'insertparagraph': case 'insertlinebreak':	return ed && istextarea(i);
	}
	return ed && FIELDCMDS.has(c);
}
function fieldcmd(i, c, v) {
	const clip = c === 'cut' || c === 'copy' || c === 'paste';
	if (clip)
		return clipcommand(c, i, 0);
	if (!fieldcan(i, c))
		return false;
	const [s, e] = fieldsel(i), x = rawvalue(i);
	const go = (type, data, a, b) => { keepfield(i, () => fieldedit(i, type, data, a, b, true)); return true; };
	switch (c) {
	case 'selectall':	putsel(i, 0, x.length); return true;
	case 'undo': case 'redo':
		rework(c === 'undo' ? UNDO : REDO, i);
		fire(wrap(i), 'input', {bubbles: true, composed: true, inputType: c === 'undo' ? 'historyUndo' : 'historyRedo', data: null}, InputEvent);
		return true;
	case 'delete':	return go('deleteContentBackward', null, s === e ? prevch(x, s) : s, e);
	case 'forwarddelete':	return go('deleteContentForward', null, s, s === e ? nextch(x, s) : e);
	case 'insertparagraph':	return go('insertParagraph', '\n', s, e);
	case 'insertlinebreak':	return go('insertLineBreak', null, s, e);
	case 'inserthtml': {
		const t = EDITED.createElement('template');
		t.innerHTML = v;
		v = t.content.textContent;
	}
	}
	return go('insertText', istextarea(i) ? v : v.replace(/[\r\n]+/g, ' '), s, e);
}

function makeediting() {
const words = (s) => new Set(s.split(' '));
const PROHIBITED = words('address article aside blockquote caption center col colgroup dd details dir div dl dt fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hgroup hr li listing menu nav ol p plaintext pre section summary table tbody td tfoot th thead tr ul xmp');
const INLINECONTENTS = words('a abbr b bdi bdo cite code dfn em h1 h2 h3 h4 h5 h6 i kbd mark p pre q rp rt ruby s samp small span strong sub sup u var acronym listing strike xmp big blink font marquee nobr tt');
const NONLISTSINGLE = words('address div h1 h2 h3 h4 h5 h6 listing p pre xmp');
const FORMATTABLE = words('address article aside blockquote dd div dl dt footer h1 h2 h3 h4 h5 h6 header hgroup main nav p pre section');	// (browsers' list)
const REMOVEFORMAT = words('abbr acronym b bdi bdo big blink cite code dfn em font i ins kbd mark nobr q s samp small span strike strong sub sup tt u var');
const HEADINGS = words('h1 h2 h3 h4 h5 h6');
const VOIDS = words('area base br col embed hr img input link meta source track wbr');
const REPLACED = words('img input select textarea button video audio canvas iframe object embed meter progress svg math');

let csswith = false, separator = 'div';

// ---- nodes ----

const ishtml = (n, ...l) => !!n && n.nodeType === 1 && N.ns(idof(n)) === 0 && (!l.length || l.includes(N.name(idof(n))));
const isin = (n, set) => ishtml(n) && set.has(N.name(idof(n)));
const istext = (n) => !!n && N.kind(idof(n)) === TEXT;
const cs = (n, p) => N.computed(idof(n), p) || '';
const ceof = (n) => { const v = ishtml(n) ? N.attr(idof(n), 'contenteditable') : null; return v === null ? null : lowascii(v); };
const ishost = (n) => { const v = ceof(n); return v === '' || v === 'true' || v === 'plaintext-only' || DESIGNMODE && v !== 'false' && n.ownerDocument && n.ownerDocument._design && n === n.ownerDocument.documentElement; };
function editable(n) {
	if (!n || ishost(n) || ceof(n) === 'false')
		return false;
	const p = n.parentNode;
	if (!p || !(ishost(p) || editable(p)))
		return false;
	return ishtml(n) || (n.nodeType === 1 ? /^(svg|math)$/.test(n.localName) && N.ns(idof(n)) !== 0 : ishtml(p));
}
// something not edited in what is: gone or kept whole
const island = (n) => !!n && ceof(n) === 'false' && editorhost(n.parentNode);
function hostof(n) {
	if (!n || !ishost(n) && !editable(n))
		return null;
	while (!ishost(n))
		n = n.parentNode;
	return n;
}
const samehost = (a, b) => { const h = hostof(a); return h !== null && h === hostof(b); };
const editorhost = (n) => editable(n) || !!n && ishost(n);
const indexof = (n) => { let k = 0; for (let i = N.prev(idof(n)); i; i = N.prev(i)) k++; return k; };
const lengthof = (n) => n.nodeType === 1 || n.nodeType === 9 || n.nodeType === 11 ? N.children(idof(n), false).length : n.nodeType === 10 ? 0 : N.data(idof(n)).length;
const kids = (n) => N.children(idof(n), false).map(wrap);
const kidat = (n, k) => k < 0 || !n || istext(n) ? null : kids(n)[k] || null;
function isblock(n) {
	if (!n)
		return false;
	if (n.nodeType === 9 || n.nodeType === 11)
		return true;
	if (n.nodeType !== 1)
		return false;
	const d = indocument(idof(n)) ? cs(n, 'display') : '';
	return d ? !/^(inline|inline-block|inline-table|none)$/.test(d) : PROHIBITED.has(n.localName);
}
const isinline = (n) => !!n && !isblock(n);
const isnone = (n) => { for (let p = n; p; p = p.parentNode) if (p.nodeType === 1 && cs(p, 'display') === 'none') return true; return false; };
function* ancestors(n, self) {
	for (let p = self ? n : n.parentNode; p; p = p.parentNode)
		yield p;
}
const under = (n, a) => n !== a && a.contains(n);	// a descendant of
function nextnode(n) { return n.firstChild || afternode(n); }
function afternode(n) {
	for (; n; n = n.parentNode)
		if (n.nextSibling)
			return n.nextSibling;
	return null;
}
function prevnode(n) {
	if (!n.previousSibling)
		return n.parentNode;
	for (n = n.previousSibling; n.lastChild; )
		n = n.lastChild;
	return n;
}

// ---- what shows ----

function iswhite(n) {
	if (!istext(n))
		return false;
	const s = N.data(idof(n));
	if (s === '')
		return true;
	const p = n.parentNode;
	if (!p || p.nodeType !== 1 || !/^[\t\n\r ]+$/.test(s))
		return false;
	const w = cs(p, 'white-space');
	return w === 'normal' || w === 'nowrap' || w === 'pre-line' && !s.includes('\n');
}
function collapsedwhite(n) {
	if (!iswhite(n))
		return false;
	if (N.data(idof(n)) === '')
		return true;
	let a = n.parentNode;
	if (!a || isnone(a))
		return true;
	while (!isblock(a) && a.parentNode)
		a = a.parentNode;
	for (const step of [prevnode, nextnode])
		for (let r = n; r && under(r, a); ) {
			r = step(r);
			if (!r || isblock(r) || ishtml(r, 'br'))
				return true;
			if (istext(r) && !iswhite(r) || ishtml(r, 'img'))
				break;
		}
	return false;
}
// what comes next on n's line, or before it: a break, a block (null), or
// something with a width
function online(n, back) {
	const drawn = (e) => {	// what of e is first met, or undefined
		if (e.nodeType !== 1)
			return istext(e) && !iswhite(e) ? e : undefined;
		if (cs(e, 'display') === 'none')
			return undefined;
		if (ishtml(e, 'br') || isin(e, REPLACED))
			return e;
		if (isblock(e))
			return null;
		if (cs(e, 'display') !== 'inline')
			return e;
		for (let c = back ? e.lastChild : e.firstChild; c; c = back ? c.previousSibling : c.nextSibling) {
			const r = drawn(c);
			if (r !== undefined)
				return r;
		}
		return undefined;
	};
	for (;;) {
		const s = back ? n.previousSibling : n.nextSibling;
		if (s) {
			const r = drawn(s);
			if (r !== undefined)
				return r;
			n = s;
			continue;
		}
		n = n.parentNode;
		if (!n || isblock(n) || n.nodeType !== 1 || cs(n, 'display') !== 'inline')
			return null;
	}
}
const collapsedbreak = (br) => ishtml(br, 'br') && online(br, false) === null;
function extraneous(br) {
	if (!ishtml(br, 'br') || ishtml(br.parentNode, 'li') && lengthof(br.parentNode) === 1)
		return false;
	if (online(br, false) !== null)
		return false;
	const b = online(br, true);
	return b !== null && !ishtml(b, 'br');
}
function shows(n) {	// visible
	if (!n || isnone(n))
		return false;
	return showing(n);
}
function showing(n) {
	if (n.nodeType === 1 && cs(n, 'display') === 'none')
		return false;
	if (isblock(n) || istext(n) && !collapsedwhite(n) || ishtml(n, 'img') || ishtml(n, 'br') && !extraneous(n))
		return true;
	return kids(n).some(showing);
}
function blockprop(n) {
	if (collapsedbreak(n) && !extraneous(n))
		return true;
	if (n.nodeType !== 1 || !isinline(n))
		return false;
	let has = false;
	for (const c of kids(n)) {
		if (blockprop(c))
			has = true;
		else if (shows(c))
			return false;
	}
	return has;
}

// ---- changes to the tree ----

const doc = () => EDITED;
const make = (name) => doc().createElement(name);
const drop = (n) => { if (n && n.parentNode) n.parentNode.removeChild(n); };
// n put at place k of p, the ranges about it moved with it
function moveto(n, p, k) {
	if (k < 0)
		k = lengthof(p);
	const old = n.parentNode, at = old ? indexof(n) : -1, i = idof(n), pi = idof(p), oi = old ? idof(old) : 0;
	const inside = (x) => { for (; x; x = N.parent(x)) if (x === i) return true; return false; };
	const saved = liveranges().map((r) => {
		const [a, ao, b, bo] = r._points();
		return [r, ...[[a, ao], [b, bo]].map(([x, o]) => {
			if (inside(x))
				return [x, o];
			if (x === pi && o > k)
				o++;
			if (x === oi && (o === at || o === at + 1)) {
				x = pi;
				o += k - at;
			} else if (x === oi && o > at + 1)
				o--;
			return [x, o];
		})];
	});
	p.insertBefore(n, kids(p)[k] || null);
	for (const [r, s, e] of saved)
		r._set(s, e);
}
const before = (n, ref) => moveto(n, ref.parentNode, indexof(ref));
const endof = (n, p) => moveto(n, p, -1);
function rename(e, name) {	// set the tag name
	if (ishtml(e, name) || !e.parentNode)
		return e;
	const r = make(name);
	e.parentNode.insertBefore(r, e);
	for (const a of [...e.attributes])
		r.setAttributeNS(a.namespaceURI, a.name, a.value);
	while (e.firstChild)
		endof(e.firstChild, r);
	drop(e);
	return r;
}
function nobreakbefore(n) {
	let r = n.previousSibling;
	if (!r)
		return;
	while (r.lastChild)
		r = r.lastChild;
	while (r && !shows(r) && !extraneous(r) && r !== n.parentNode)
		r = prevnode(r);
	if (r && editable(r) && extraneous(r))
		drop(r);
}
function nobreakatend(n) {
	let r = n;
	while (r.lastChild)
		r = r.lastChild;
	while (r && !shows(r) && !extraneous(r) && r !== n)
		r = prevnode(r);
	if (r && editable(r) && extraneous(r)) {
		while (editable(r.parentNode) && !shows(r.parentNode))
			r = r.parentNode;
		drop(r);
	}
}
const nobreaks = (n) => { nobreakbefore(n); nobreakatend(n); };

function wraplist(l, alike = () => false, instead = () => null, keepbreak = false) {	// (keepbreak: that before it)
	l = l.slice();
	if (!l.length || l.every((n) => !shows(n) && !ishtml(n, 'br')) || !l[0].parentNode)
		return null;
	const last = () => l[l.length - 1];
	if (isinline(last()) && !ishtml(last(), 'br') && ishtml(last().nextSibling, 'br'))
		l.push(last().nextSibling);
	while (l[0].previousSibling && !shows(l[0].previousSibling))
		l.unshift(l[0].previousSibling);
	while (last().nextSibling && !shows(last().nextSibling))
		l.push(last().nextSibling);
	let p;
	if (editable(l[0].previousSibling) && alike(l[0].previousSibling))
		p = l[0].previousSibling;
	else if (editable(last().nextSibling) && alike(last().nextSibling))
		p = last().nextSibling;
	else
		p = instead();
	if (!p)
		return null;
	if (!p.parentNode) {
		const up = l[0].parentNode, k = indexof(l[0]), i = idof(up);
		up.insertBefore(p, l[0]);
		for (const r of liveranges()) {
			const [a, ao, b, bo] = r._points();
			if (a === i && ao === k || b === i && bo === k)
				r._set([a, a === i && ao === k ? ao + 1 : ao], [b, b === i && bo === k ? bo + 1 : bo]);
		}
	}
	const old = l[0].parentNode;
	const seen = (a, back) => (back ? a.slice().reverse() : a).find(shows);
	if (idof(p) !== idof(l[0]) && pointcmp(idof(old), indexof(l[0]), idof(p.parentNode), indexof(p)) > 0) {
		if (!isinline(p) && isinline(seen(kids(p), true)) && isinline(seen(l)) && !ishtml(p.lastChild, 'br'))
			p.appendChild(make('br'));
		for (const n of l)
			endof(n, p);
	} else {
		if (!isinline(p) && isinline(seen(kids(p))) && isinline(seen(l, true)) && !ishtml(last(), 'br'))
			p.insertBefore(make('br'), p.firstChild);
		for (const n of l.slice().reverse())
			moveto(n, p, 0);
	}
	if (editable(old) && !old.firstChild)
		drop(old);
	const x = p.nextSibling;
	if (editable(x) && alike(x)) {
		if (!isinline(p) && isinline(p.lastChild) && isinline(x.firstChild) && !ishtml(p.lastChild, 'br'))
			p.appendChild(make('br'));
		while (x.firstChild)
			endof(x.firstChild, p);
		drop(x);
	}
	keepbreak ? nobreakatend(p) : nobreaks(p);
	return p;
}

// ---- what may be in what ----

const LEFT = {colgroup: 'col', table: 'caption col colgroup tbody td tfoot th thead tr', tbody: 'td th tr', tfoot: 'td th tr', thead: 'td th tr', tr: 'td th',
	dl: 'dt dd', dir: 'dir li ol ul', ol: 'dir li ol ul', ul: 'dir li ol ul', hgroup: 'h1 h2 h3 h4 h5 h6'};
for (const k of Object.keys(LEFT))
	LEFT[k] = words(LEFT[k]);
const NOWHERE = words('body caption col colgroup frame frameset head html tbody td tfoot th thead tr');
const TABLEPARTS = words('caption col colgroup tbody td tfoot th thead tr');
const nameof = (x) => typeof x === 'string' ? x : ishtml(x) ? N.name(idof(x)) : '';
function mayhold(p, c) {	// whether c is an allowed child of p
	const pn = nameof(p);
	if (/^(colgroup|table|tbody|tfoot|thead|tr)$/.test(pn) && typeof c !== 'string' && istext(c) && !/^[ \t\n\f\r]*$/.test(N.data(idof(c))))
		return false;
	if (/^(script|style|plaintext|xmp)$/.test(pn) && (typeof c === 'string' || !istext(c)))
		return false;
	if (typeof c !== 'string') {
		if (c.nodeType === 9 || c.nodeType === 10 || c.nodeType === 11)
			return false;
		if (!ishtml(c))
			return true;
		c = nameof(c);
	}
	if (ishtml(p)) {
		const up = [...ancestors(p, true)];
		if (c === 'a' && up.some((x) => ishtml(x, 'a')) || PROHIBITED.has(c) && up.some((x) => isin(x, INLINECONTENTS)) || HEADINGS.has(c) && up.some((x) => isin(x, HEADINGS)))
			return false;
	} else if (typeof p !== 'string')
		return p.nodeType === 1 || p.nodeType === 11;
	if (Object.hasOwn(LEFT, pn))
		return LEFT[pn].has(c);
	if (NOWHERE.has(c) || (c === 'dd' || c === 'dt') && pn !== 'dl' || c === 'li' && pn !== 'ol' && pn !== 'ul')
		return false;
	return !(pn === 'a' && c === 'a' || (pn === 'dd' || pn === 'dt') && (c === 'dd' || c === 'dt') || HEADINGS.has(pn) && HEADINGS.has(c) || pn === 'li' && c === 'li' ||
		pn === 'nobr' && c === 'nobr' || INLINECONTENTS.has(pn) && PROHIBITED.has(c) || (pn === 'td' || pn === 'th') && TABLEPARTS.has(c));
}

// ---- what a range holds ----

const active = () => SELECTION.rangeCount ? SELECTION.getRangeAt(0) : null;
const startof = (r) => [r.startContainer, r.startOffset];
const endofrange = (r) => [r.endContainer, r.endOffset];
const cmp = ([a, ao], [b, bo]) => pointcmp(idof(a), ao, idof(b), bo);
function holds(r, n) {	// n is contained in r
	return cmp([n, 0], startof(r)) > 0 && cmp([n, lengthof(n)], endofrange(r)) < 0;
}
function* span(r) {	// the nodes from r's start to its end, more than it holds
	const [a, ao] = startof(r), [b, bo] = endofrange(r);
	let n = a.firstChild ? kidat(a, ao) || afternode(a) : a;
	const end = b.firstChild ? kidat(b, bo) || afternode(b) : nextnode(b);
	for (; n && n !== end; n = nextnode(n))
		yield n;
}
function held(r, f = () => true) {
	const l = [];
	for (const n of span(r))
		if (holds(r, n) && f(n))
			l.push(n);
	return l;
}
// (the topmost alone: none under the last of the list)
function heldtops(r, f) {
	const l = [];
	for (const n of span(r))
		if (holds(r, n) && !(l.length && under(n, l[l.length - 1])) && f(n))
			l.push(n);
	return l;
}
function effectively(r, n) {	// effectively contained
	if (r.collapsed)
		return false;
	if (holds(r, n))
		return true;
	const [a, ao] = startof(r), [b, bo] = endofrange(r);
	if (n === a && istext(n) && lengthof(n) !== ao || n === b && istext(n) && bo !== 0)
		return true;
	return !!n.firstChild && (!under(a, n) || !istext(a) || ao === 0) && (!under(b, n) || !istext(b) || bo === lengthof(b)) && kids(n).every((c) => effectively(r, c));
}
function effective(r, f = () => true) {
	if (!r || r.collapsed)
		return [];
	let n = r.startContainer;
	while (n.parentNode && effectively(r, n.parentNode))
		n = n.parentNode;
	const end = afternode(r.endContainer), l = [];
	for (; n && n !== end; n = nextnode(n))
		if (effectively(r, n) && f(n))
			l.push(n);
	return l;
}
const formattable = (n) => editable(n) && (istext(n) || ishtml(n, 'img', 'br')) && shows(n);

// ---- the commands' values ----

const PROPERTY = {backcolor: 'background-color', bold: 'font-weight', fontname: 'font-family', fontsize: 'font-size', forecolor: 'color', hilitecolor: 'background-color', italic: 'font-style'};
const ACTIVATED = {bold: ['bold', '600', '700', '800', '900'], italic: ['italic', 'oblique'], strikethrough: ['line-through'], subscript: ['subscript'], superscript: ['superscript'], underline: ['underline']};
const SIZES = ['x-small', 'small', 'medium', 'large', 'x-large', 'xx-large', 'xxx-large'], SIZEPX = ['10px', '13px', '16px', '18px', '24px', '32px', '48px'];
const colourof = (s) => /^\s*currentcolor\s*$/i.test(s) ? null : ccolour(0, s);
const clear = (s) => { const c = colourof(s); return c !== null && c[3] === 0; };
function equal(cmd, a, b) {	// equivalent values
	if (a === null || b === null)
		return a === b;
	if (/color$/.test(cmd)) {
		const x = colourof(a), y = colourof(b);
		return x && y ? x.every((v, k) => v === y[k]) : !x && !y;
	}
	if (cmd === 'bold')
		a = a === 'bold' ? '700' : a === 'normal' ? '400' : a, b = b === 'bold' ? '700' : b === 'normal' ? '400' : b;
	return a === b;
}
function alike(cmd, a, b) {	// loosely
	if (equal(cmd, a, b))
		return true;
	if (cmd !== 'fontsize' || a === null || b === null)
		return false;
	const px = (s) => { const k = SIZES.indexOf(s); return k < 0 ? s : SIZEPX[k]; };
	return (SIZES.includes(a) || SIZES.includes(b)) && px(a) === px(b);
}
// the CSS properties a style attribute sets, a shorthand's as one
function stylesets(e) {
	const l = new Set(), s = e.style;
	for (let k = 0; k < s.length; k++)
		l.add(s[k].replace(/^text-decoration-.*/, 'text-decoration'));
	return l;
}
const styled = (e, p) => N.attr(idof(e), 'style') !== null ? e.style.getPropertyValue(p) : '';
const lines = (e) => styled(e, 'text-decoration-line') || styled(e, 'text-decoration');
const setslines = (e) => N.attr(idof(e), 'style') !== null && stylesets(e).has('text-decoration');

function valueat(n, cmd) {	// the effective command value
	if (n.nodeType !== 1) {
		n = n.parentNode;
		if (!n || n.nodeType !== 1)
			return null;
	}
	switch (cmd) {
	case 'createlink': case 'unlink':
		while (n && !(ishtml(n, 'a') && N.attr(idof(n), 'href') !== null))
			n = n.parentNode;
		return n ? N.attr(idof(n), 'href') : null;
	case 'backcolor': case 'hilitecolor':
		while (clear(cs(n, 'background-color')) && n.parentNode && n.parentNode.nodeType === 1)
			n = n.parentNode;
		return cs(n, 'background-color');
	case 'subscript': case 'superscript': {
		let sub = false, sup = false;
		for (; n && isinline(n); n = n.parentNode)
			if (ishtml(n, 'sub'))
				sub = true;
			else if (ishtml(n, 'sup'))
				sup = true;
		return sub && sup ? 'mixed' : sub ? 'subscript' : sup ? 'superscript' : null;
	}
	case 'strikethrough': case 'underline': {
		const want = cmd === 'underline' ? 'underline' : 'line-through';
		for (; n && n.nodeType === 1; n = n.parentNode)
			if (cs(n, 'text-decoration-line').includes(want))
				return want;
		return null;
	}
	}
	return cs(n, PROPERTY[cmd]);
}
function legacysize(v) {	// a <font size>'s keyword, or null
	const m = /^[ \t\n\f\r]*([-+]?)(\d+)/.exec(v);
	if (!m)
		return null;
	const k = Math.min(7, Math.max(1, m[1] === '+' ? 3 + +m[2] : m[1] === '-' ? 3 - +m[2] : +m[2]));
	return SIZES[k - 1];
}
function valueof(e, cmd) {	// the specified command value
	const i = idof(e);
	if ((cmd === 'backcolor' || cmd === 'hilitecolor') && connected(i) && cs(e, 'display') !== 'inline')
		return null;
	switch (cmd) {
	case 'createlink': case 'unlink':
		return ishtml(e, 'a') ? N.attr(i, 'href') : null;
	case 'subscript': case 'superscript':
		return ishtml(e, 'sup') ? 'superscript' : ishtml(e, 'sub') ? 'subscript' : null;
	case 'strikethrough':
		return setslines(e) ? lines(e).includes('line-through') ? 'line-through' : null : ishtml(e, 's', 'strike') ? 'line-through' : null;
	case 'underline':
		return setslines(e) ? lines(e).includes('underline') ? 'underline' : null : ishtml(e, 'u') ? 'underline' : null;
	}
	const p = PROPERTY[cmd];
	if (!p)
		return null;
	const v = styled(e, p);
	if (v !== '')
		return v;
	if (ishtml(e, 'font')) {
		if (cmd === 'forecolor' && N.attr(i, 'color') !== null)
			return colourof(N.attr(i, 'color')) ? N.attr(i, 'color') : cs(e, 'color') || N.attr(i, 'color');
		if (cmd === 'fontname' && N.attr(i, 'face') !== null)
			return N.attr(i, 'face');
		if (cmd === 'fontsize' && N.attr(i, 'size') !== null)
			return legacysize(N.attr(i, 'size'));
	}
	return cmd === 'bold' && ishtml(e, 'b', 'strong') ? 'bold' : cmd === 'italic' && ishtml(e, 'i', 'em') ? 'italic' : null;
}
const MODNAMES = ['b', 'em', 'i', 's', 'span', 'strike', 'strong', 'sub', 'sup', 'u'];
const attrnames = (e) => [...e.attributes].map((a) => a.name);
function modifiable(e) {
	if (!ishtml(e))
		return false;
	const ok = ishtml(e, ...MODNAMES) ? ['style'] : ishtml(e, 'font') ? ['style', 'color', 'face', 'size'] : ishtml(e, 'a') ? ['style', 'href'] : null;
	return !!ok && attrnames(e).every((a) => ok.includes(a));
}
function simplemodifiable(e) {
	if (!ishtml(e, 'a', 'font', ...MODNAMES))
		return false;
	const l = attrnames(e);
	if (!l.length)
		return true;
	if (l.length > 1)
		return false;
	if (l[0] !== 'style')
		return ishtml(e, 'a') && l[0] === 'href' || ishtml(e, 'font') && ['color', 'face', 'size'].includes(l[0]);
	const p = [...stylesets(e)];
	if (!p.length)
		return true;
	if (p.length > 1)
		return false;
	return ishtml(e, 'b', 'strong') && p[0] === 'font-weight' || ishtml(e, 'i', 'em') && p[0] === 'font-style' || ishtml(e, 'a', 'font', 'span') && p[0] !== 'text-decoration' ||
		ishtml(e, 'a', 'font', 's', 'span', 'strike', 'u') && p[0] === 'text-decoration' && /^(line-through|underline|overline|none)$/.test(lines(e));
}

const RECORDED = ['subscript', 'bold', 'fontname', 'fontsize', 'forecolor', 'hilitecolor', 'italic', 'strikethrough', 'underline'];
const elementof = (n) => n && n.nodeType !== 1 ? n.parentNode : n;
function valued(n, cmd) {	// the nearest element that says a value for cmd, or null
	let a = elementof(n);
	while (a && a.nodeType === 1 && valueof(a, cmd) === null)
		a = a.parentNode;
	return a && a.nodeType === 1 ? a : null;
}
function recordvalues(l) {
	const r = [];
	for (const n of l)
		for (const c of RECORDED) {
			const a = valued(n, c);
			r.push([n, c, a ? valueof(a, c) : null]);
		}
	return r;
}
function restorevalues(l, joined = false) {	// (joined: to other text in its block)
	for (const [n, c, v] of l) {
		const a = valued(n, c);
		if (v === null && a) {
			if (!isblock(a) || !joined || c !== 'fontsize')
				pushdown(n, c, null);
		}
		else if (a ? !equal(c, valueof(a, c), v) : v !== null)
			forcevalue(n, c, v);
	}
}
function unstyle(e, p) {
	if (N.attr(idof(e), 'style') === null)
		return;
	e.style.removeProperty(p);
	if (!e.style.length)
		e.removeAttribute('style');
}
function clearvalue(e, cmd) {
	if (!editable(e) || valueof(e, cmd) === null)
		return [];
	if (simplemodifiable(e)) {
		const l = kids(e);
		for (const c of l)
			before(c, e);
		drop(e);
		return l;
	}
	const line = cmd === 'strikethrough' ? 'line-through' : cmd === 'underline' ? 'underline' : null;
	if (line && setslines(e) && lines(e).includes(line)) {
		const left = lines(e).split(/\s+/).filter((x) => x !== line).join(' ');
		if (left)
			e.style.setProperty('text-decoration', left);
		else
			unstyle(e, 'text-decoration');
	}
	if (PROPERTY[cmd])
		unstyle(e, PROPERTY[cmd]);
	if (ishtml(e, 'font')) {
		const a = {forecolor: 'color', fontname: 'face', fontsize: 'size'}[cmd];
		if (a)
			e.removeAttribute(a);
	}
	if (ishtml(e, 'a') && (cmd === 'createlink' || cmd === 'unlink'))
		e.removeAttribute('href');
	return valueof(e, cmd) === null ? [] : [rename(e, 'span')];
}
function pushdown(n, cmd, v) {
	const top = n.parentNode;
	if (!top || top.nodeType !== 1 || alike(cmd, valueat(n, cmd), v))
		return;
	const up = [];
	let a = top;
	while (a && a.nodeType === 1 && editable(a) && !alike(cmd, valueat(a, cmd), v)) {
		up.push(a);
		a = a.parentNode;
	}
	if (!up.length)
		return;
	let put = valueof(up[up.length - 1], cmd);
	if (put === null && put !== v)
		return;
	const over = up[up.length - 1].parentNode;
	if (v !== null && !alike(cmd, over ? valueat(over, cmd) : null, v))
		return;
	while (up.length) {
		a = up.pop();
		const own = valueof(a, cmd);
		if (own !== null)
			put = own;
		const l = kids(a);
		if (own !== null)
			clearvalue(a, cmd);
		for (const c of l) {
			if (c === n || c === up[up.length - 1])
				continue;
			if (c.nodeType === 1) {
				const s = valueof(c, cmd);
				if (s !== null && !equal(cmd, s, put))
					continue;
			}
			forcevalue(c, cmd, put);
		}
	}
}
function reorder(n, cmd, v) {	// modifiable descendants
	if (!n)
		return;
	let c = n;
	while (modifiable(c) && lengthof(c) === 1 && modifiable(c.firstChild) && (!simplemodifiable(c) || !equal(cmd, valueof(c, cmd), v)))
		c = c.firstChild;
	if (c === n || !simplemodifiable(c) || !equal(cmd, valueof(c, cmd), v) || !alike(cmd, valueat(c, cmd), v))
		return;
	while (c.firstChild)
		before(c.firstChild, c);
	n.parentNode.insertBefore(c, n.nextSibling);
	endof(n, c);
}
function forcevalue(n, cmd, v) {
	if (!n.parentNode || v === null)
		return;
	const inner = () => {
		for (const c of kids(n))
			if (c.nodeType !== 1 || [null, true].includes(valueof(c, cmd) === null ? null : equal(cmd, valueof(c, cmd), v)))
				forcevalue(c, cmd, v);
	};
	if (cmd === 'fontsize' && valued(n, cmd) && equal(cmd, valueof(valued(n, cmd), cmd), v))
		return;
	const block = n.nodeType === 1 && isblock(n) && !isin(n, REPLACED);	// (an item of a flex container, say)
	if (mayhold('span', n) && !block) {
		reorder(n.previousSibling, cmd, v);
		reorder(n.nextSibling, cmd, v);
		wraplist([n], (x) => simplemodifiable(x) && equal(cmd, valueof(x, cmd), v) && alike(cmd, valueat(x, cmd), v));
	}
	if (!shows(n) || alike(cmd, valueat(n, cmd), v))
		return;
	if (!mayhold('span', n) || block) {
		inner();
		return;
	}
	let p = null;
	if (!csswith) {
		if (cmd === 'bold' && (v === 'bold' || v === '700'))
			p = make('b');
		else if (cmd === 'italic' && v === 'italic')
			p = make('i');
		else if (cmd === 'strikethrough' && v === 'line-through')
			p = make('strike');	// (as browsers have it; the draft has <s>)
		else if (cmd === 'underline' && v === 'underline')
			p = make('u');
		else if (cmd === 'forecolor') {
			const c = colourof(v);
			if (c && c[3] === 255) {
				p = make('font');
				p.setAttribute('color', chex(c.slice(0, 3)));
			}
		} else if (cmd === 'fontname') {
			p = make('font');
			p.setAttribute('face', v);
		}
	}
	if (cmd === 'createlink' || cmd === 'unlink') {
		p = make('a');
		p.setAttribute('href', v);
		for (let a = n.parentNode; a; a = a.parentNode)
			if (ishtml(a, 'a'))
				a = rename(a, 'span');
	}
	if (cmd === 'fontsize' && SIZES.includes(v) && (!csswith || v === 'xxx-large')) {
		p = make('font');
		p.setAttribute('size', String(SIZES.indexOf(v) + 1));
	}
	if (cmd === 'subscript' || cmd === 'superscript')
		p = v === 'subscript' ? make('sub') : v === 'superscript' ? make('sup') : p;
	if (!p)
		p = make('span');
	const q = n.parentNode;	// (one <font> says it all)
	if (ishtml(p, 'font') && ishtml(q, 'font') && editable(q) && lengthof(q) === 1 && attrnames(q).every((a) => /^(color|face|size)$/.test(a) && !p.hasAttribute(a))) {
		for (const a of attrnames(p))
			q.setAttribute(a, p.getAttribute(a));
		return;
	}
	if (ishtml(p, 'font') && ishtml(n, 'font') && attrnames(n).every((a) => /^(color|face|size)$/.test(a) && !p.hasAttribute(a))) {
		for (const a of attrnames(p))
			n.setAttribute(a, p.getAttribute(a));
		return;
	}
	n.parentNode.insertBefore(p, n);
	if (PROPERTY[cmd] && !alike(cmd, valueat(p, cmd), v) && !(cmd === 'fontsize' && ishtml(p, 'font')))
		p.style.setProperty(PROPERTY[cmd], v);
	for (const [c, x] of [['strikethrough', 'line-through'], ['underline', 'underline']])
		if (cmd === c && v === x && valueat(p, cmd) !== x)
			p.style.setProperty('text-decoration', x);
	endof(n, p);
	if (n.nodeType === 1 && !alike(cmd, valueat(n, cmd), v)) {
		before(n, p);
		drop(p);
		inner();
	}
}
function splitends(r) {	// so that the range's ends are not inside editable text
	let [a, ao] = startof(r);
	if (editable(a) && istext(a) && ao !== 0 && ao !== lengthof(a)) {
		const b = a.splitText(ao), [e, eo] = endofrange(r);
		r.setStart(b, 0);
		if (e === a)
			r.setEnd(b, eo - ao);
	}
	const [b, bo] = endofrange(r);
	if (editable(b) && istext(b) && bo !== 0 && bo !== lengthof(b))
		b.splitText(bo);
}
// what of an element that says a value the range has only one end in: cut
// off from the rest of it, and so all in the range
function cutloose(r, cmd, v) {
	const s = r.startContainer, e = r.endContainer;
	for (const [n, o, other, late] of [[s, r.startOffset, e, false], [e, r.endOffset, s, true]])
		for (const x of [...ancestors(n, true)]) {
			if (x.nodeType !== 1 || !isinline(x) || !editable(x) || x.contains(other) || !simplemodifiable(x) || valueof(x, cmd) === null || alike(cmd, valueat(x, cmd), v))
				continue;
			const p = active(), q = new Range();
			const [a, ao] = late ? endofrange(p) : startof(p);
			if (!x.contains(a))
				continue;
			q.setStart(x, 0);
			q.setEnd(a, ao);
			if (!q.toString() || q.toString() === x.textContent)
				continue;
			const w = x.cloneNode(false), k = [startof(p), endofrange(p)];
			w.removeAttribute('id');
			w.appendChild(q.extractContents());
			before(w, x);
			SELECTION.setBaseAndExtent(...(late ? k[0] : [x, 0]), ...(late ? [w, lengthof(w)] : k[1]));
		}
	return active();
}
function setvalue(cmd, v) {	// the selection's value
	let r = active();
	if (!effective(r, formattable).length) {
		if (ACTIVATED[cmd])
			setstate(cmd, ACTIVATED[cmd].includes(v));
		if (cmd === 'subscript')
			setstate('superscript', null);
		if (cmd === 'superscript')
			setstate('subscript', null);
		if (v === null)
			setover(cmd, null);
		else if (cmd === 'createlink' || HASVALUE.has(cmd))
			setover(cmd, v);
		return;
	}
	splitends(r);
	r = active();
	if (/^(fontsize|forecolor)$/.test(cmd))
		r = cutloose(r, cmd, v);
	for (const e of effective(r, (n) => n.nodeType === 1 && editable(n)))
		clearvalue(e, cmd);
	for (const n of effective(active(), editable)) {
		pushdown(n, cmd, v);
		if (mayhold('span', n))
			forcevalue(n, cmd, v);
	}
}

// ---- overrides: what the next text typed is to be, by state and value ----

const HASVALUE = words('backcolor fontname fontsize forecolor hilitecolor');
let states = new Map(), overs = new Map(), at = '';
const where = () => { const r = active(); return r ? r._points().join() : ''; };
function over(m, cmd) {
	if (at !== where() && (states.size || overs.size))
		(states.clear(), overs.clear());	// (the selection has changed since)
	return m.has(cmd) ? m.get(cmd) : null;
}
function setin(m, cmd, v) {
	over(m, cmd);
	at = where();
	if (v === null)
		m.delete(cmd);
	else
		m.set(cmd, v);
}
const stateover = (cmd) => over(states, cmd), setstate = (cmd, v) => setin(states, cmd, v);
const canon = (cmd) => cmd === 'backcolor' ? 'hilitecolor' : cmd;	// (theirs is one)
const valueover = (cmd) => over(overs, canon(cmd)), setover = (cmd, v) => setin(overs, canon(cmd), v);

const STATED = ['bold', 'italic', 'strikethrough', 'subscript', 'superscript', 'underline'];
function recordovers() {
	const l = [];
	if (valueover('createlink') !== null)
		l.push(['createlink', valueover('createlink')]);
	for (const c of ['fontname', 'fontsize', 'forecolor', 'hilitecolor'])	// (outmost first)
		if (valueover(c) !== null)
			l.push([c, valueover(c)]);
	stateover('bold');
	for (const [c, v] of states)
		l.push([c, v]);
	return l;
}
function recordstates() {
	const n = effective(active(), formattable)[0], l = [];
	if (!istext(n))
		return l;
	const a = [...ancestors(n)].find((x) => ishtml(x, 'a') && x.hasAttribute('href')), links = (c) => !!a && valueat(n, c) === valueat(a, c);	// (a link's own look, which nothing typed after it has)
	const bk = blockof(n), own = (c) => bk && bk.nodeType === 1 && valueat(n, c) === valueat(bk, c);	// (nor what is only its block's)
	l.push(['createlink', valueat(n, 'createlink')]);
	for (const c of STATED)
		if (!own(c) && (c !== 'underline' || !links(c)))
			l.push([c, ACTIVATED[c].includes(valueat(n, c))]);
	for (const c of ['fontname', 'forecolor', 'hilitecolor'])
		if (!own(c) && (c !== 'forecolor' || !links(c)))
			l.push([c, COMMANDS[c].value()]);
	if (!own('fontsize') && ![...ancestors(n)].some((x) => ishtml(x, 'sub', 'sup')))
		l.push(['fontsize', valueat(n, 'fontsize')]);
	const depth = ([c]) => { const x = valued(n, c); return x ? [...ancestors(x)].length : 0; };	// (what is outmost first)
	return l.map((x) => [depth(x), x]).sort((a, b) => a[0] - b[0]).map((x) => x[1]);
}
const px = (s) => { const k = SIZES.indexOf(s); return parseFloat(k < 0 ? s : SIZEPX[k]); };
function legacyfont(p) {
	for (let k = 1; k < 7; k++)
		if (p < (parseFloat(SIZEPX[k - 1]) + parseFloat(SIZEPX[k])) / 2)
			return String(k);
	return '7';
}
function restorestates(l) {
	let n = effective(active(), formattable)[0];
	if (!n) {
		for (const [c, v] of l)
			if (typeof v === 'boolean')
				setstate(c, v);
			else if (typeof v === 'string')
				setover(c, v);
		return;
	}
	for (let [c, v] of [...l.filter((x) => x[0] === 'createlink'), ...l.filter((x) => x[0] !== 'createlink').reverse()]) {	// (each goes round the last)
		if (typeof v === 'boolean') {
			if (state(c) === v)
				continue;
			COMMANDS[c].action('');
		} else if (typeof v === 'string' && c !== 'createlink' && c !== 'fontsize') {
			if (equal(c, value(c), v))
				continue;
			COMMANDS[c].action(v);
		} else if (typeof v === 'string' && c === 'createlink') {
			const o = valueover(c);
			if (o !== null ? o === v : valueat(n, c) === v)
				continue;
			COMMANDS[c].action(v);
		} else if (typeof v === 'string') {
			const o = valueover(c);
			if (o !== null ? o === v : alike(c, valueat(n, c), v))
				continue;
			COMMANDS[c].action(legacyfont(px(v)));
		} else
			continue;
		n = effective(active(), formattable)[0] || n;
	}
}

// ---- blocks ----

const indents = (n) => ishtml(n, 'blockquote') || ishtml(n, 'div') && [...stylesets(n)].some((p) => p.startsWith('margin'));
const simpleindents = (n) => indents(n) && attrnames(n).every((a) => a === 'dir' || a === 'style' && [...stylesets(n)].every((p) => /^(margin|border|padding)/.test(p)));
const nonlistsingle = (n) => isin(n, NONLISTSINGLE);
const single = (n) => nonlistsingle(n) || ishtml(n, 'li', 'dt', 'dd');
const islist = (n) => ishtml(n, 'ol', 'ul');
const isprohibited = (n) => isin(n, PROHIBITED);
const blockof = (n) => { while (n && isinline(n)) n = n.parentNode; return n; };
const someallows = (n) => [...ancestors(n)].some((a) => samehost(a, n) && mayhold(a, n));

function fixancestors(n) {
	if (!editable(n))
		return;
	if (!someallows(n)) {
		if (ishtml(n, 'dd', 'dt')) {
			wraplist([n], (x) => ishtml(x, 'dl') && !x.attributes.length, () => make('dl'));
			return;
		}
		if (!mayhold(hostof(n), 'p') || !isprohibited(n))
			return;
		n = rename(n, separator);
		fixancestors(n);
		for (const c of kids(n))
			if (isprohibited(c)) {
				const v = recordvalues([c]);
				splitparent([c]);
				restorevalues(v);
			}
		return;
	}
	const v = recordvalues([n]);
	while (n.parentNode && !mayhold(n.parentNode, n)) {
		const p = n.parentNode;
		splitparent([n]);
		if (n.parentNode === p)
			break;
	}
	restorevalues(v);
}
function normalizesub(item) {	// sublists
	if (!ishtml(item, 'li') || !editable(item) || !editable(item.parentNode))
		return;
	let fresh = null;
	while (kids(item).some(islist)) {
		const c = item.lastChild;
		if (islist(c) || !fresh && istext(c) && /^[ \t\n\f\r]*$/.test(N.data(idof(c)))) {
			fresh = null;
			moveto(c, item.parentNode, indexof(item) + 1);
		} else {
			if (!fresh) {
				fresh = make('li');
				item.parentNode.insertBefore(fresh, item.nextSibling);
			}
			moveto(c, fresh, 0);
		}
	}
}
function liststate() {
	const r = active();
	if (!r)
		return 'none';
	const l = heldtops(blockextend(r), (n) => editable(n) && !indents(n) && (islist(n) || islist(n.parentNode) || mayhold('li', n)));
	if (!l.length)
		return 'none';
	const of = (n, t) => ishtml(n, t) || ishtml(n.parentNode, t) || ishtml(n.parentNode, 'li') && ishtml(n.parentNode.parentNode, t);
	const has = (n, t) => ishtml(n, t) || n.nodeType === 1 && N.descendants(idof(n), 'name', t).length > 0;
	if (l.every((n) => of(n, 'ol') && !has(n, 'ul')))
		return 'ol';
	if (l.every((n) => of(n, 'ul') && !has(n, 'ol')))
		return 'ul';
	const ol = l.some((n) => of(n, 'ol') || has(n, 'ol')), ul = l.some((n) => of(n, 'ul') || has(n, 'ul'));
	return ol && ul ? 'mixed' : ol ? 'mixed ol' : ul ? 'mixed ul' : 'none';
}
function alignment(n) {
	while (n && (n.nodeType !== 1 || /^(inline|none)$/.test(cs(n, 'display'))))
		n = n.parentNode;
	if (!n || n.nodeType !== 1)
		return 'left';
	const v = cs(n, 'text-align').replace(/^-webkit-/, ''), rtl = cs(n, 'direction') === 'rtl';
	return v === 'start' || v === 'auto' ? rtl ? 'right' : 'left' : v === 'end' ? rtl ? 'left' : 'right' : /^(center|justify|left|right)$/.test(v) ? v : 'left';
}
function nextpoint([n, o]) {
	const len = lengthof(n);
	if (!len)
		return null;
	if (o === len && n.parentNode && isinline(n))
		return [n.parentNode, 1 + indexof(n)];
	const c = kidat(n, o);
	return c && lengthof(c) && isinline(c) ? [c, 0] : null;
}
function prevpoint([n, o]) {
	if (!lengthof(n))
		return null;
	if (o === 0 && n.parentNode && isinline(n))
		return [n.parentNode, indexof(n)];
	const c = kidat(n, o - 1);
	return c && lengthof(c) && isinline(c) ? [c, lengthof(c)] : null;
}
function furthest(step, p) {
	for (let q; (q = step(p)); )
		p = q;
	return p;
}
const blockstart = ([n, o]) => { if (!n.parentNode && o === 0) return true; const c = kidat(n, o - 1); return !!c && (isblock(c) || ishtml(c, 'br')) && shows(c); };
const blockend = ([n, o]) => { if (!n.parentNode && o === lengthof(n)) return true; const c = kidat(n, o); return !!c && isblock(c) && shows(c); };
const blockedge = (p) => blockstart(p) || blockend(p);
function blockextend(r) {
	let [a, ao] = startof(r), [b, bo] = endofrange(r);
	const topli = (n) => { let t = null; for (const x of ancestors(n, true)) if (ishtml(x, 'li')) t = x; return t; };
	const la = topli(a);
	if (la)
		[a, ao] = [la.parentNode, indexof(la)];
	if (!blockstart([a, ao]))
		do {
			if (ao === 0)
				[a, ao] = [a.parentNode, indexof(a)];
			else
				ao--;
		} while (!blockedge([a, ao]));
	while (ao === 0 && a.parentNode)
		[a, ao] = [a.parentNode, indexof(a)];
	const lb = topli(b);
	if (lb)
		[b, bo] = [lb.parentNode, indexof(lb) + 1];
	if (!blockend([b, bo]))
		do {
			if (bo === lengthof(b))
				[b, bo] = [b.parentNode, indexof(b) + 1];
			else
				bo++;
		} while (!blockedge([b, bo]));
	while (b.parentNode && bo === lengthof(b))
		[b, bo] = [b.parentNode, indexof(b) + 1];
	const x = new Range();
	x.setStart(a, ao);
	x.setEnd(b, bo);
	return x;
}
function followsbreak(n) {
	let o = 0;
	while (!blockedge([n, o])) {
		const c = kidat(n, o - 1);
		if (c && shows(c))
			return false;
		if (o === 0 || !n.firstChild)
			[n, o] = [n.parentNode, indexof(n)];
		else
			[n, o] = [c, lengthof(c)];
	}
	return true;
}
function precedesbreak(n) {
	let o = lengthof(n);
	while (!blockedge([n, o])) {
		const c = kidat(n, o);
		if (c && shows(c))
			return false;
		if (o === lengthof(n) || !n.firstChild)
			[n, o] = [n.parentNode, indexof(n) + 1];
		else
			[n, o] = [c, 0];
	}
	return true;
}
function splitparent(l) {
	const p = l[0].parentNode;
	if (!editable(p) || !p.parentNode)
		return;
	const has = (n) => l.includes(n), last = l[l.length - 1];
	if (has(p.firstChild))
		nobreakbefore(p);
	const follows = has(p.firstChild) && followsbreak(p), precedes = has(p.lastChild) && precedesbreak(p);
	if (!has(p.firstChild) && has(p.lastChild)) {
		for (const n of l.slice().reverse())
			moveto(n, p.parentNode, indexof(p) + 1);
		if (precedes && !precedesbreak(last))
			last.parentNode.insertBefore(make('br'), last.nextSibling);
		nobreakatend(p);
		return;
	}
	if (!has(p.firstChild)) {
		const c = p.cloneNode(false);
		p.removeAttribute('id');
		p.parentNode.insertBefore(c, p);
		while (l[0].previousSibling)
			endof(p.firstChild, c);
	}
	for (const n of l)
		before(n, p);
	if (follows && !followsbreak(l[0]))
		l[0].parentNode.insertBefore(make('br'), l[0]);
	if (isinline(last) && !ishtml(last, 'br') && ishtml(p.firstChild, 'br') && !isinline(p))
		drop(p.firstChild);
	if (!p.firstChild) {
		drop(p);
		if (precedes && !precedesbreak(last))
			last.parentNode.insertBefore(make('br'), last.nextSibling);
	} else
		nobreakbefore(p);
	if (!last.nextSibling && last.parentNode)
		nobreakatend(last.parentNode);
}
function unwrapnode(n) {	// removed, its descendants kept
	if (n.firstChild)
		splitparent(kids(n));
	else
		drop(n);
}

// ---- white space ----

// (as Chromium spells them: a run that shows whole, a no-break space first)
function spaces(n, start, end) {
	if (n === 1)
		return start || end ? '\u00a0' : ' ';
	let s = '';
	for (let i = 0; i < n; i++)
		s += i % 2 === 0 || i === n - 1 && end ? '\u00a0' : ' ';
	return s;
}
// t's run of white space about its character o, spelt so
function respell(t, o) {
	const s = N.data(idof(t)), ws = /[ \u00a0]/;
	if (keepswhite(t) || !editable(t))
		return;
	let a = o, b = o;
	while (a > 0 && ws.test(s[a - 1]))
		a--;
	while (b < s.length && ws.test(s[b]))
		b++;
	const want = spaces(b - a, a === 0, b === s.length);
	for (let k = 0; k < want.length; k++)
		if (want[k] !== s[a + k]) {
			t.insertData(a + k, want[k]);
			t.deleteData(a + k + 1, 1);
		}
}
// the text next on the line, or before
function linetext(n, back) {
	const h = hostof(n);
	for (;;) {
		let m = back ? n.previousSibling : n.nextSibling;
		while (!m) {
			n = n.parentNode;
			if (!n || n === h || isblock(n))
				return null;
			m = back ? n.previousSibling : n.nextSibling;
		}
		for (n = m; ; n = m) {
			if (n.nodeType === 1 && (isblock(n) || ishtml(n, 'br') || isin(n, REPLACED) || island(n)))
				return null;
			m = back ? n.lastChild : n.firstChild;
			if (!m)
				break;
		}
		if (istext(n) && lengthof(n))
			return n;
	}
}
// the white space about a point where something was taken out or put in
function respellat([n, o], own = false) {	// (own: that in its own text alone)
	if (!editorhost(n))
		return;
	if (!istext(n)) {
		let c = kidat(n, o - 1), d = kidat(n, o);
		while (c && c.lastChild && isinline(c))
			c = c.lastChild;
		while (d && d.firstChild && isinline(d))
			d = d.firstChild;
		if (istext(c))
			[n, o] = [c, lengthof(c)];
		else if (istext(d))
			[n, o] = [d, 0];
		else
			return;
	}
	if (o < lengthof(n))
		return respell(n, o);
	const next = own ? null : linetext(n, false);
	next ? respell(next, 0) : respell(n, o);
}
// text that a line now ends in or begins with: no space there is lost
function endtext(t, start) {
	const s = istext(t) && editable(t) && !keepswhite(t) ? N.data(idof(t)) : '', k = start ? 0 : s.length - 1;
	if (s[k] === ' ') {
		t.insertData(k, '\u00a0');
		t.deleteData(k + 1, 1);
	}
}
const keepswhite = (t) => /^pre(-wrap)?$/.test(t.parentNode && t.parentNode.nodeType === 1 ? cs(t.parentNode, 'white-space') : '');
// white space about the point that does not show, taken out
function tidy([n, o]) {
	if (!editorhost(n))
		return;
	let a = n, ao = o;
	const charat = (t, k) => N.data(idof(t))[k];
	for (;;) {
		const c = kidat(a, ao - 1);
		if (c && samehost(a, c))
			[a, ao] = [c, lengthof(c)];
		else if (ao === 0 && !followsbreak(a) && samehost(a, a.parentNode))
			[a, ao] = [a.parentNode, indexof(a)];
		else if (istext(a) && ao !== 0 && !keepswhite(a) && /[ \u00a0]/.test(charat(a, ao - 1)))
			ao--;
		else
			break;
	}
	let b = a, bo = ao, len = 0, eat = ao === 0 && followsbreak(a);
	for (;;) {
		const c = kidat(b, bo);
		if (c && samehost(b, c))
			[b, bo] = [c, 0];
		else if (bo === lengthof(b) && !precedesbreak(b) && samehost(b, b.parentNode))
			[b, bo] = [b.parentNode, indexof(b) + 1];
		else if (istext(b) && bo !== lengthof(b) && !keepswhite(b) && /[ \u00a0]/.test(charat(b, bo))) {
			const sp = charat(b, bo) === ' ';
			if (eat && sp) {
				b.deleteData(bo, 1);
				continue;
			}
			eat = sp;
			bo++;
			len++;
		} else
			break;
	}
	while (cmp([a, ao], [b, bo]) < 0) {
			const c = kidat(b, bo - 1);
			if (c && samehost(b, c))
				[b, bo] = [c, lengthof(c)];
			else if (bo === 0 && samehost(b, b.parentNode))
				[b, bo] = [b.parentNode, indexof(b)];
			else if (istext(b) && bo === lengthof(b) && bo > 0 && !keepswhite(b) && charat(b, bo - 1) === ' ' && precedesbreak(b)) {
				bo--;
				len--;
				b.deleteData(bo, 1);
			} else
				break;
		}
}

// ---- joining lines ----

// the text that n, or what is last in it, is, if a line feed is a break in it
function lastfeed(n) {
	while (n && n.nodeType === 1 && isinline(n) && n.lastChild && editable(n))
		n = n.lastChild;
	return istext(n) && editable(n) && keepslines(n) ? n : null;
}
// The first line of what is in p from its child n on, cut from what comes
// after it (the break that ended it goes, but of a line that is only that):
// children of p.
const keepslines = (t) => /^(pre|pre-wrap|pre-line|break-spaces)$/.test(t.parentNode && t.parentNode.nodeType === 1 ? cs(t.parentNode, 'white-space') : '');
function firstline(p, first) {
	const deeper = (n) => n.nodeType === 1 && n.firstChild && !island(n) && editable(n) && cs(n, 'display') === 'inline' && !isin(n, REPLACED);
	let q = null, at = null, any = false;	// what is after the line begins with q's child at
	const walk = (n) => {
		for (; n; n = n.nextSibling) {
			if (isblock(n))
				return [q, at] = [n.parentNode, n];
			if (ishtml(n, 'br')) {
				[q, at] = [n.parentNode, n.nextSibling];
				if (any)
					drop(n);
				return true;
			}
			const k = istext(n) && editable(n) && keepslines(n) ? N.data(idof(n)).indexOf('\n') : -1;
			if (k >= 0) {
				const rest = N.data(idof(n)).slice(k + 1);
				[q, at] = [n.parentNode, n.nextSibling];
				if (rest) {
					at = EDITED.createTextNode(rest);
					q.insertBefore(at, n.nextSibling);
				}
				if (k)
					n.deleteData(k, lengthof(n) - k);
				else
					drop(n);
				return true;
			}
			if (deeper(n)) {
				if (walk(n.firstChild))
					return true;
			} else
				any = any || shows(n);
		}
		return false;
	};
	const was = first.previousSibling;
	if (walk(first))
		while (q !== p) {
			const up = q.parentNode;
			if (at) {
				if (q.firstChild === at)
					at = q;	// (nothing of the line in it)
				else {
					const c = q.cloneNode(false);
					c.removeAttribute('id');
					up.insertBefore(c, q.nextSibling);
					while (at) {
						const next = at.nextSibling;
						endof(at, c);
						at = next;
					}
					at = c;
				}
			} else {
				at = q.nextSibling;
				if (!q.firstChild)
					drop(q);
			}
			q = up;
		}
	const l = [];
	for (let n = was ? was.nextSibling : p.firstChild; n && n !== at; n = n.nextSibling)
		l.push(n);
	return l;
}
const said = (rules, n) => [...rules].some((r) => r.style && r.selectorText !== undefined && r.style.whiteSpace && n.matches(r.selectorText) || r.cssRules && said(r.cssRules, n));
function barepre(n) {	// white space n has only as <pre> does
	for (; n && editorhost(n); n = n.parentNode)
		if (n.nodeType === 1 && n.style && n.style.whiteSpace)
			return false;
		else if (ishtml(n, 'pre', 'listing'))
			return ![...EDITED.styleSheets].some((s) => { try { return said(s.cssRules, n); } catch (x) { return false; } });
	return false;
}
// the nodes of l, moved by f to another block, keep the white-space they
// had (as browsers have it: not one that is only <pre>'s own)
function keepingwhite(l, from, to, f) {
	const ws = (n) => cs(n.nodeType === 1 ? n : n.parentNode, 'white-space'), had = l.map(ws), keep = !barepre(from) && !barepre(to);
	f();
	if (!keep)
		return;
	let run = [];
	const done = () => {
		if (run.length) {
			const s = make('span');
			s.style.whiteSpace = run[0][1];
			before(s, run[0][0]);
			for (const [n] of run)
				endof(n, s);
			run = [];
		}
	};
	l.forEach((n, i) => {
		if (!n.isConnected || n.nodeType !== 1 && !istext(n) || cs(n.parentNode, 'white-space') === had[i] || n.nodeType === 1 && n.style.whiteSpace)
			done();
		else if (n.nodeType === 1) {
			done();
			if (!ishtml(n, 'br'))
				n.style.whiteSpace = had[i];
		} else {
			if (run.length && run[0][1] !== had[i])
				done();
			run.push([n, had[i]]);
		}
	});
	done();
}

// ---- deleting ----

function deleteselection({merge = true, strip = true, back = false, front = false} = {}) {
	let r = active();
	if (!r)
		return;
	{	// (the line feed that is all a host in a line has holds its line open)
		const s0 = r.startContainer, h = ishost(s0) && r.endContainer === s0 ? s0 : hostof(s0), t = h && h.firstChild;
		if (t && isinline(h) && lengthof(h) === 1 && istext(t) && N.data(idof(t)) === '\n' && keepslines(t)) {
			SELECTION.collapse(t, 0);
			return;
		}
	}
	{	// (all of a page that is edited whole: what is in its body goes, and not that)
		const b = r.startContainer.ownerDocument && r.startContainer.ownerDocument.body;
		if (b && editable(b) && !r.collapsed && !(b.contains(r.startContainer) && b.contains(r.endContainer)) && r.intersectsNode(b)) {
			const s = b.contains(r.startContainer) ? startof(r) : [b, 0], e = b.contains(r.endContainer) ? endofrange(r) : [b, lengthof(b)];
			SELECTION.setBaseAndExtent(...s, ...e);
			r = active();
		}
	}
	const first = r.collapsed ? null : effective(r, formattable)[0] || null, direct = first && first.parentNode, from = r.startContainer;
	let whole = null;	// the inline elements the first text is in, that the selection begins before
	for (let x = first; x && isinline(x) && !x.contains(from) && editable(x); x = x.parentNode)
		whole = x.nodeType === 1 ? x : whole;
	const asit = (l) => {
		if (!whole || !whole.isConnected || !whole.textContent)
			{
				if (!strip && first && !istext(first) && whole && whole.isConnected) {
					SELECTION.collapse(whole.parentNode, indexof(whole));
					drop(whole);
				}
				return restorestates(istext(first) ? l : []);
			}
		let t = whole;
		while (t.firstChild)
			t = t.firstChild;
		if (!strip && istext(first) && istext(t) && !front)
			SELECTION.collapse(t, 0);
		else if (!strip && (front || !istext(first)))
			SELECTION.collapse(whole.parentNode, indexof(whole));
	};	// (what is left of them stays as it is, and the caret before)
	tidy(startof(r));
	tidy(endofrange(active()));
	r = active();
	let [a, ao] = furthest(nextpoint, startof(r)), [b, bo] = furthest(prevpoint, endofrange(r));
	// (what is not edited goes whole, or not at all)
	const island0 = (n) => { let t = null; for (const x of ancestors(n, true)) { if (island(x)) t = x; if (ishost(x) && editorhost(x) && !editable(x)) break; } return t; };
	const ia = island0(a), ib = island0(b);
	if (ia && ia.parentNode)
		[a, ao] = [ia.parentNode, indexof(ia)];
	if (ib && ib.parentNode)
		[b, bo] = [ib.parentNode, indexof(ib) + 1];
	const fold = () => { back ? SELECTION.collapseToEnd() : SELECTION.collapseToStart(); };
	if (cmp([b, bo], [a, ao]) <= 0) {
		fold();
		return;
	}
	if (istext(a) && ao === 0)
		[a, ao] = [a.parentNode, indexof(a)];
	if (istext(b) && bo === lengthof(b))
		[b, bo] = [b.parentNode, indexof(b) + 1];
	SELECTION.collapse(a, ao);
	SELECTION.extend(b, bo);
	const blockup = (n) => {
		while (n.parentNode && samehost(n, n.parentNode) && isinline(n))
			n = n.parentNode;
		return !isblock(n) && !ishost(n) || !mayhold(n, 'span') || ishtml(n, 'td', 'th') ? null : n;
	};
	const sb = blockup(active().startContainer);
	let eb = blockup(active().endContainer);
	const overrides = recordstates();
	if (a === b && editable(a) && istext(a)) {
		a.deleteData(ao, bo - ao);
		if (!shows(a) && (a.previousSibling || a.nextSibling || !isblock(a.parentNode)) && online(a, true) === null && online(a, false) === null && !keepswhite(a)) {
			let x = a;
			while (isinline(x.parentNode) && editable(x.parentNode) && !x.parentNode.textContent.trim())
				x = x.parentNode;
			if (isblock(x.parentNode) && kids(x.parentNode).some((k) => k !== x && isblock(k) && shows(k))) {
				const br = make('br');
				x.parentNode.insertBefore(br, x);
				drop(x);
				SELECTION.collapse(br.parentNode, indexof(br));
				asit(overrides);
				return;
			}
		}
		respellat([a, ao]);
		fold();
		asit(overrides);
		return;
	}
	if (editable(a) && istext(a))
		a.deleteData(ao, lengthof(a) - ao);
	const l = heldtops(active(), (n) => (editable(n) || island(n)) && !ishtml(n, 'thead', 'tbody', 'tfoot', 'tr', 'th', 'td'));
	const gone = new Set(l.filter((n) => eb && eb.contains(n)));	// (of the last line)
	for (const n of l) {
		let p = n.parentNode;
		p.removeChild(n);
		if (strip || !p.contains(a))	// (before the line is given what holds it open, as browsers have it)
			while (editable(p) && isinline(p) && !lengthof(p) && p.parentNode) {
				const g = p.parentNode;
				g.removeChild(p);
				p = g;
			}
		if (sb && sb === eb && isinline(n) && !ishtml(n, 'br') && isblock(p) && !ishtml(p, 'ul', 'ol', 'dl', 'table', 'tbody', 'tr') && editorhost(p) && kids(p).some((x) => isblock(x) && shows(x)) && !(active().startContainer !== p && p.contains(active().startContainer))) {
			let k = active().startContainer === p ? active().startOffset : -1;
			const edge = (x, back) => { while (x && !shows(x) && !ishtml(x, 'br')) x = back ? x.previousSibling : x.nextSibling; return !x || isblock(x); };
			if (k >= 0 && edge(kidat(p, k - 1), true) && edge(kidat(p, k), false)) {
				p.insertBefore(make('br'), kidat(p, k));
				SELECTION.collapse(p, k);
				continue;
			}
		}
		const bk = blockof(p);
		if (bk && !kids(bk).some(shows) && editorhost(p) && !(ishost(p) && isinline(p)))
			p.appendChild(make('br'));
	}
	if (editable(b) && istext(b))
		b.deleteData(0, bo);
	const says = (x) => kids(x).some((k) => shows(k) && !ishtml(k, 'br'));
	if (sb && sb === eb && !says(sb) && first && first.parentNode === null && direct === sb)
		bare = ishtml(sb, 'div') ? sb : sb.parentNode;
	respellat(startof(active()));
	respellat(endofrange(active()));
	if (!merge || !sb || !eb || !samehost(sb, eb) || sb === eb) {
		fold();
		asit(overrides);
		return;
	}
	if (lengthof(sb) === 1 && blockprop(sb.firstChild))
		drop(sb.firstChild);
	let seam = istext(eb.firstChild) ? eb.firstChild : null;
	let values;
	if (sb.contains(eb)) {
		let ref = eb;
		while (ref.parentNode !== sb)
			ref = ref.parentNode;
		SELECTION.collapse(sb, indexof(ref));
		// (nothing left of the line before: it goes, and the block is as it was)
		let was = ref.previousSibling;
		while (was && !shows(was) && !ishtml(was, 'br'))
			was = was.previousSibling;
		const fed = lastfeed(was) && /\n$/.test(N.data(idof(lastfeed(was))));	// (a line feed ended the line before)
		if (eb.firstChild && kids(eb).some(shows) && isinline(eb.firstChild) && (l.some((n) => n.parentNode === null && !gone.has(n)) || fed) && (was ? isblock(was) || ishtml(was, 'br') || fed : ishost(sb))) {
			SELECTION.collapse(eb, 0);
			respellat([eb, 0]);
			restorestates(overrides);
			return;
		}
		if (!eb.firstChild) {
			while (editable(eb) && lengthof(eb.parentNode) === 1 && eb.parentNode !== sb) {
				const p = eb;
				eb = eb.parentNode;
				eb.removeChild(p);
			}
			if (editable(eb) && !isinline(eb) && isinline(eb.previousSibling) && isinline(eb.nextSibling))
				eb.parentNode.insertBefore(make('br'), eb.nextSibling);
			if (editable(eb))
				drop(eb);
			restorestates(overrides);
			return;
		}
		if (!isinline(eb.firstChild)) {
			restorestates(overrides);
			return;
		}
		const joined = says(eb) && ref.previousSibling && kids(sb).slice(0, indexof(ref)).some((k) => shows(k) && !ishtml(k, 'br'));
		const c = firstline(eb, eb.firstChild), alone = !isinline(eb);
		values = recordvalues(c);
		keepingwhite(c, eb, sb, () => {
			for (const n of c)
				before(n, ref);
		});
		for (let p = eb; p !== sb && p.parentNode && !p.firstChild; ) {
			const g = p.parentNode;
			drop(p);
			p = g;
		}
		if (joined && !kids(sb).some(isblock))	// (what else is in it is lines of its own)
			bare = sb;
		if (alone && c.length && !ishtml(c[c.length - 1], 'br') && isinline(c[c.length - 1].nextSibling) && !precedesbreak(c[c.length - 1]))
			c[c.length - 1].parentNode.insertBefore(make('br'), c[c.length - 1].nextSibling);
		if (c.length && editable(c[0].previousSibling) && ishtml(c[0].previousSibling, 'br'))
			drop(c[0].previousSibling);
	} else if (eb.contains(sb)) {
		SELECTION.collapse(sb, lengthof(sb));
		let ref = sb;
		while (ref.parentNode !== eb)
			ref = ref.parentNode;
		if (isinline(ref.nextSibling) && ishtml(sb.lastChild, 'br'))
			drop(sb.lastChild);
		const mv = ref.nextSibling ? firstline(eb, ref.nextSibling) : [];
		if (!ishost(eb) && mv.some((k) => shows(k) && !ishtml(k, 'br')))
			bare = sb;
		seam = istext(mv[0]) ? mv[0] : null;
		values = recordvalues(mv);
		keepingwhite(mv, eb, sb, () => {
			for (const n of mv)
				endof(n, sb);
		});
	} else {
		SELECTION.collapse(sb, lengthof(sb));
		if (isinline(eb.firstChild) && ishtml(sb.lastChild, 'br'))
			drop(sb.lastChild);
		// (all that is in it, unless it lays out white space another way)
		const mv = eb.firstChild && !isblock(eb.firstChild) && cs(sb, 'white-space') !== cs(eb, 'white-space') ? firstline(eb, eb.firstChild) : kids(eb);
		values = recordvalues(mv);
		keepingwhite(mv, eb, sb, () => {
			for (const n of mv)
				endof(n, sb);
		});
		while (!eb.firstChild && eb.parentNode) {
			const p = eb.parentNode;
			p.removeChild(eb);
			eb = p;
		}
	}
	const twin = (n) => ['ol', 'ul'].some((t) => ishtml(n, t) && ishtml(n.nextSibling, t)) && editable(n) && samehost(n, n.nextSibling);
	for (let n = sb; ; ) {
		while (n && !twin(n))
			n = n.parentNode;
		if (!n)
			break;
		while (n.nextSibling.firstChild)
			endof(n.nextSibling.firstChild, n);
		drop(n.nextSibling);
	}
	restorevalues(values, true);
	if (!sb.firstChild)
		sb.appendChild(make('br'));
	nobreakatend(sb);
	for (const t of [seam && seam.previousSibling, seam])	// (white space either side of the join is one run)
		if (istext(t) && istext(t.nextSibling) && editable(t) && !keepswhite(t)) {
			const u = t.nextSibling, m = /[ \u00a0]*$/.exec(N.data(idof(t)))[0].length, k = /^[ \u00a0]*/.exec(N.data(idof(u)))[0].length;
			if (!m || !k)
				continue;
			const s = spaces(m + k, m === lengthof(t), k === lengthof(u) && !linetext(u, false));
			for (let i = 0; i < m + k; i++) {
				const [x, j] = i < m ? [t, lengthof(t) - m + i] : [u, i - m];
				if (N.data(idof(x))[j] !== s[i]) {
					x.insertData(j, s[i]);
					x.deleteData(j + 1, 1);
				}
			}
			break;
		}
	restorestates(overrides);
}

// n, if it is a <div> with no attributes that is all there is in what it
// is in, gone: the line in it has been emptied, or joined to another
let bare = null;
function baredivs() {
	const n = bare, r = active();
	if (!n || !r || !n.isConnected || !editable(n) || !samehost(n, n.parentNode) || !ishtml(n, 'div') || n.attributes.length || n.previousSibling || n.nextSibling)
		return;
	const [c, o] = startof(r), p = n.parentNode;
	unwrapnode(n);
	if (c === n)
		SELECTION.collapse(p, o);
}

// ---- lists, indenting, alignment ----

function indentlist(l) {
	if (!l.length)
		return;
	const p = l[0].parentNode;
	if (islist(p)) {
		const t = p.localName;
		wraplist(l, (n) => ishtml(n, t), () => make(t));
		return;
	}
	const w = wraplist(l, simpleindents, () => make('blockquote'));
	if (w)
		fixancestors(w);
}
function outdentnode(n) {
	if (!editable(n))
		return;
	if (simpleindents(n)) {
		unwrapnode(n);
		return;
	}
	if (indents(n)) {
		n.removeAttribute('dir');
		for (const p of ['margin', 'padding', 'border'])
			unstyle(n, p);
		rename(n, 'div');
		return;
	}
	const climb = (stop) => {
		const l = [];
		let a = n.parentNode;
		while (a && a.nodeType === 1 && editable(a) && !stop(a) && !islist(a)) {
			l.push(a);
			a = a.parentNode;
		}
		return [a, l];
	};
	let [a, l] = climb(simpleindents);
	if (!editable(a) || !simpleindents(a))
		[a, l] = climb(indents);
	const found = editable(a) && indents(a);
	if (islist(n) && !found) {
		for (const k of ['reversed', 'start', 'type'])
			n.removeAttribute(k);
		const c = kids(n);
		if (n.attributes.length && !islist(n.parentNode))
			rename(n, 'div');
		else {
			const v = recordvalues(c);
			unwrapnode(n);
			restorevalues(v);
		}
		for (const x of c)
			fixancestors(x);
		return;
	}
	if (!found)
		return;
	l.push(a);
	const orig = a;
	while (l.length) {
		a = l.pop();
		const t = n.parentNode === a ? n : l[l.length - 1];
		if (isinline(t) && !ishtml(t, 'br') && ishtml(t.nextSibling, 'br'))
			drop(t.nextSibling);
		const all = kids(a), k = all.indexOf(t);
		indentlist(all.slice(0, k));
		indentlist(all.slice(k + 1));
	}
	outdentnode(orig);
}
const itemsof = (r) => [...new Set([...ancestors(r.startContainer, true), ...ancestors(r.endContainer, true)])].filter((n) => ishtml(n, 'li'));
const run = (l, f = () => true) => {	// the first of l and those that follow it as siblings, taken off
	const s = [l.shift()];
	while (l.length && l[0] === s[s.length - 1].nextSibling && f(l[0], s))
		s.push(l.shift());
	return s;
};
function togglelists(tag) {
	const on = liststate() !== tag, other = tag === 'ol' ? 'ul' : 'ol';
	for (const i of itemsof(active()))
		normalizesub(i);
	const r = blockextend(active());
	{	// (a selection that ends before anything of a block is not of that)
		const a = active(), [n, o] = endofrange(a), bk = blockof(n);
		if (!a.collapsed && bk && bk.nodeType === 1 && !bk.contains(a.startContainer) && editable(bk) && blockstart(furthest(prevpoint, [n, o])) && !new Range().toString.call((() => { const x = new Range(); x.setStart(bk, 0); x.setEnd(n, o); return x; })()))
			if (cmp(startof(r), [bk.parentNode, indexof(bk)]) < 0)
				r.setEnd(bk.parentNode, indexof(bk));
	}
	if (on)
		for (const list of held(r, (n) => editable(n) && ishtml(n, other))) {
			if (editable(list.previousSibling) && ishtml(list.previousSibling, tag) || editable(list.nextSibling) && ishtml(list.nextSibling, tag)) {
				const c = kids(list), v = recordvalues(c);
				if (!c.length)
					continue;
				splitparent(c);
				wraplist(c, (n) => ishtml(n, tag));
				restorevalues(v);
			} else
				rename(list, tag);
		}
	let l = heldtops(r, (n) => editable(n) && !indents(n) && (islist(n) || islist(n.parentNode) || mayhold('li', n)));
	if (on)
		l = l.filter((n) => !islist(n) || islist(n.parentNode));
	if (!on) {
		while (l.length) {
			if (ishtml(l[0], tag)) {
				outdentnode(l.shift());
				continue;
			}
			const s = run(l, (n) => !ishtml(n, tag)), v = recordvalues(s);
			splitparent(s);
			for (const n of s)
				fixancestors(n);
			restorevalues(v);
		}
		return;
	}
	while (l.length) {
		const s = [];
		while (!s.length || l.length && l[0] === s[s.length - 1].nextSibling) {
			if (ishtml(l[0], 'p', 'div'))
				s.push(rename(l.shift(), 'li'));
			else if (ishtml(l[0], 'li', 'ol', 'ul'))
				s.push(l.shift());
			else {
				const w = [];
				while (!w.length || l.length && l[0] === w[w.length - 1].nextSibling && isinline(l[0]) && isinline(w[w.length - 1]) && !ishtml(w[w.length - 1], 'br'))
					w.push(l.shift());
				const li = wraplist(w, undefined, () => make('li'));
				if (li)
					s.push(li);
				else if (!s.length)
					break;
			}
			if (!l.length)
				break;
		}
		if (!s.length || ishtml(s[0].parentNode, tag) || s.every(islist))
			continue;
		if (ishtml(s[0].parentNode, other)) {
			const v = recordvalues(s);
			splitparent(s);
			wraplist(s, (n) => ishtml(n, tag), () => make(tag));
			restorevalues(v);
			continue;
		}
		const w = wraplist(s, (n) => ishtml(n, tag), () => {
			const p = s[0].parentNode, list = p.previousSibling;
			if (!editable(p) || !simpleindents(p) || !editable(list) || !ishtml(list, tag))
				return make(tag);
			if (list.lastChild)
				normalizesub(list.lastChild);
			if (!editable(list.lastChild) || !ishtml(list.lastChild, tag))
				list.appendChild(make(tag));
			return list.lastChild;
		});
		if (w && !w.hasAttribute('dir') && s[0].hasAttribute('dir')) {	// (a direction is the list's)
			w.setAttribute('dir', s[0].getAttribute('dir'));
			for (const x of s)
				if (x.parentNode === w)
					x.removeAttribute('dir');
		}
		if (w)
			fixancestors(w);
	}
}
function justify(how) {
	const aligned = (n) => n.nodeType === 1 && editable(n) && (N.attr(idof(n), 'align') !== null || styled(n, 'text-align') !== '' || ishtml(n, 'center'));
	for (const e of held(blockextend(active()), aligned)) {
		e.removeAttribute('align');
		unstyle(e, 'text-align');
		if (ishtml(e, 'div', 'span', 'center') && !e.attributes.length)
			unwrapnode(e);
		else if (ishtml(e, 'center'))
			rename(e, 'div');
	}
	const l = heldtops(blockextend(active()), (n) => editable(n) && mayhold('div', n) && alignment(n) !== how);
	while (l.length)
		wraplist(run(l), (n) => ishtml(n, 'div') && attrnames(n).length > 0 && [...n.attributes].every((a) => a.name === 'align' ? lowascii(a.value) === how :
			a.name === 'style' && n.style.length === 1 && n.style.getPropertyValue('text-align') === how), () => {
			const d = make('div');
			d.style.setProperty('text-align', how);
			return d;
		});
}
// ---- the commands ----

const COMMANDS = {};
const def = (name, c) => { COMMANDS[name] = c; };
const leaves = () => held(blockextend(active()), (n) => editable(n) && !n.firstChild && shows(n));
const inlinestate = (cmd) => () => {
	const l = effective(active(), formattable), on = ACTIVATED[cmd];
	return l.length ? l.every((n) => on.includes(valueat(n, cmd))) : on.includes(valueat(active().startContainer, cmd));
};
const inlinemixed = (cmd) => () => {
	const l = effective(active(), formattable).map((n) => ACTIVATED[cmd].includes(valueat(n, cmd)));
	return l.includes(true) && l.includes(false);
};
const distinct = (cmd) => () => {
	const l = effective(active(), formattable).map((n) => valueat(n, cmd));
	return l.some((v) => !equal(cmd, v, l[0]));
};
const firstvalue = (cmd) => () => valueat(effective(active(), formattable)[0] || active().startContainer, cmd) ?? '';
for (const [c, on, off] of [['bold', 'bold', 'normal'], ['italic', 'italic', 'normal'], ['strikethrough', 'line-through', null], ['underline', 'underline', null]])
	def(c, {rich: true, action() { setvalue(c, state(c) ? off : on); return true; }, indeterm: inlinemixed(c), state: inlinestate(c)});
for (const c of ['subscript', 'superscript'])
	def(c, {rich: true, action() { const was = state(c); setvalue(c, null); if (!was) setvalue(c, c); return true; }, indeterm: () => {
		const l = effective(active(), formattable).map((n) => valueat(n, c));
		return l.includes('mixed') || l.includes(c) && l.some((v) => v !== c);
	}, state: inlinestate(c)});
for (const c of ['backcolor', 'forecolor', 'hilitecolor'])
	def(c, {rich: true, action(v) {
		if (!colourof(v))
			v = '#' + v;
		if (!colourof(v))
			return false;
		setvalue(c, v);
		return true;
	}, indeterm: distinct(c), value: firstvalue(c)});
def('createlink', {rich: true, action(v) {
	if (v === '')
		return false;
	const l = new Set();
	for (const n of effective(active()))
		for (const a of ancestors(n))
			if (ishtml(a, 'a') && editable(a) && N.attr(idof(a), 'href') !== null)
				l.add(a);
	for (const a of l)
		a.setAttribute('href', v);
	setvalue('createlink', v);
	return true;
}});
def('unlink', {rich: true, action() {
	const r = active(), isa = (n) => ishtml(n, 'a') && N.attr(idof(n), 'href') !== null;
	const l = new Set([...ancestors(r.startContainer, true), ...ancestors(r.endContainer, true), ...held(r)].filter(isa));
	for (const a of l)
		clearvalue(a, 'unlink');
	return true;
}});
def('fontname', {rich: true, action(v) { setvalue('fontname', v); return true; }, indeterm: distinct('fontname'), value: firstvalue('fontname')});
def('fontsize', {rich: true, action(v) {
	const m = /^[ \t\n\f\r]*([-+]?)(\d+(?:\.\d+)?|\.\d+)(?:[eE][-+]?\d+)?[ \t\n\f\r]*$/.exec(v);
	if (!m)
		return false;
	const k = parseInt(m[2], 10) || 0, n = m[1] === '+' ? k + 3 : m[1] === '-' ? 3 - k : k;
	setvalue('fontsize', SIZES[Math.min(7, Math.max(1, n)) - 1]);
	return true;
}, indeterm: distinct('fontsize'), value: () => legacyfont(px(firstvalue('fontsize')()))});
def('removeformat', {rich: true, action() {
	const cand = (n) => editable(n) && isin(n, REMOVEFORMAT);
	for (const e of effective(active(), cand)) {
		while (e.firstChild)
			before(e.firstChild, e);
		drop(e);
	}
	splitends(active());
	for (const n of effective(active(), editable))
		while (cand(n.parentNode) && samehost(n, n.parentNode)) {
			const p = n.parentNode;
			splitparent([n]);
			if (n.parentNode === p)
				break;
		}
	for (const c of RECORDED)
		setvalue(c, null);
	return true;
}});
for (const how of ['center', 'full', 'left', 'right']) {
	const v = how === 'full' ? 'justify' : how;
	def('justify' + how, {rich: true, keeps: true, action() { justify(v); return true; },
		indeterm() { const l = leaves().map((n) => alignment(n) === v); return l.includes(true) && l.includes(false); },
		state() { const l = leaves(); return l.length > 0 && l.every((n) => alignment(n) === v); },
		value() { const l = leaves(); return l.length ? alignment(l[0]) : 'left'; }});
}
for (const [c, tag] of [['insertorderedlist', 'ol'], ['insertunorderedlist', 'ul']])
	def(c, {rich: true, keeps: true, action() { togglelists(tag); return true; }, indeterm: () => ['mixed', 'mixed ' + tag].includes(liststate()), state: () => liststate() === tag});
def('indent', {rich: true, keeps: true, action() {
	for (const i of itemsof(active()))
		normalizesub(i);
	const l = heldtops(blockextend(active()), (n) => editable(n) && (mayhold('div', n) || mayhold('ol', n)));
	const f = l.find(shows);
	if (ishtml(f, 'li') && islist(f.parentNode)) {
		let s = f.previousSibling;
		while (s && !shows(s))
			s = s.previousSibling;
		if (ishtml(s, 'li'))
			normalizesub(s);
	}
	while (l.length)
		indentlist(run(l));
	return true;
}});
def('outdent', {rich: true, keeps: true, action() {
	for (const i of itemsof(active()))
		normalizesub(i);
	const nokids = (n) => !kids(n).some(function has(c) { return editable(c) || kids(c).some(has); });
	const l = heldtops(blockextend(active()), (n) => editable(n) && (nokids(n) || islist(n) || ishtml(n, 'li') && islist(n.parentNode)));
	while (l.length) {
		while (l.length && (islist(l[0]) || !islist(l[0].parentNode)))
			outdentnode(l.shift());
		if (!l.length)
			break;
		const s = run(l, (n) => !islist(n)), v = recordvalues(s);
		splitparent(s);
		for (const n of s)
			fixancestors(n);
		restorevalues(v);
	}
	return true;
}});
const formatname = (n) => isin(n, FORMATTABLE);
const holdsblock = (n) => N.descendants(idof(n), 'name', '*').some((i) => N.ns(i) === 0 && PROHIBITED.has(N.name(i)));
function formatof(n) {
	while (editable(n.parentNode) && samehost(n, n.parentNode) && !formatname(n))
		n = n.parentNode;
	return editable(n) && formatname(n) && !holdsblock(n) ? n.localName : '';
}
def('formatblock', {keeps: true, rich: true, action(v) {
	if (/^<[^]*>$/.test(v))
		v = v.slice(1, -1);
	v = lowascii(v);
	if (!FORMATTABLE.has(v))
		return false;
	if (commonblock() === v && COMMANDS.formatblock.value() === v && ![...ancestors(active().commonAncestorContainer, true)].some((n) => ishtml(n, v) && !holdsblock(n)))
		return true;
	const l = heldtops(blockextend(active()), (n) => editable(n) && (nonlistsingle(n) || mayhold('p', n) || ishtml(n, 'dd', 'dt')) && !holdsblock(n));
	let vals = recordvalues(l);
	for (const n of l)
		for (;;) {
			const a = [...ancestors(n)].find((x) => editable(x) && samehost(x, n) && formatname(x) && !holdsblock(x));
			if (!a)
				break;
			const p = n.parentNode;
			splitparent([n]);
			if (n.parentNode === p)
				break;
		}
	restorevalues(vals);
	while (l.length) {
		let s, style = null;
		if (ishtml(l[0], 'xmp'))
			s = [l.shift()];
		else if (single(l[0])) {
			s = kids(l[0]);
			style = N.attr(idof(l[0]), 'style');
			vals = style === null ? recordvalues(s) : [];
			unwrapnode(l[0]);
			restorevalues(vals);
			l.shift();
			if (!s.length)
				continue;
		} else
			s = run(l, (n, t) => !single(n) && !ishtml(t[t.length - 1], 'br'));
		const w = wraplist(s, (n) => v !== 'div' && v !== 'p' && v !== 'blockquote' && ishtml(n, v) && !n.attributes.length, () => make(v));
		if (w && style !== null)
			w.setAttribute('style', style);
		if (w)
			fixancestors(w);
	}
	return true;
}, indeterm: () => new Set(leaves().map(formatof)).size > 1, value: () => {
	const l = new Set(leaves().map(formatof)), v = [...l][0] || '';
	return l.size > 1 ? commonblock() === 'dl' ? 'dl' : '' : v || (l.size && [...ancestors(active().commonAncestorContainer, true)].some((x) => islist(x) || ishtml(x, 'xmp')) ? commonblock() : '');
}});
// the nearest element of those it makes, or their like, that holds all of the selection
function commonblock() {
	for (const n of ancestors(active().commonAncestorContainer, true)) {
		if (ishost(n) || !editable(n) || ishtml(n, 'table'))
			break;
		if (formatname(n) || ishtml(n, 'aside', 'blockquote', 'dl', 'footer', 'header', 'hgroup', 'main', 'nav', 'section', 'article'))
			return n.localName;
	}
	return '';
}

const select2 = (a, ao, b, bo) => { SELECTION.collapse(a, ao); SELECTION.extend(b, bo); };
const steptoparent = () => {	// off an end of text
	const [n, o] = startof(active());
	if (istext(n) && o === 0)
		SELECTION.collapse(n.parentNode, indexof(n));
	else if (istext(n) && o === lengthof(n))
		SELECTION.collapse(n.parentNode, indexof(n) + 1);
};
const aftern = (n) => SELECTION.collapse(n.parentNode, indexof(n) + 1);
def('delete', {keeps: true, action() {
	if (!active().collapsed) {
		deleteselection();
		return true;
	}
	tidy(startof(active()));
	let [n, o] = startof(active());
	for (;;) {
		const p = n.previousSibling, c = kidat(n, o - 1);
		if (o === 0 && editable(p) && !shows(p))
			drop(p);
		else if (c && editable(c) && !shows(c)) {
			drop(c);
			o--;
		} else if (!ishost(n) && (o === 0 && isinline(n) || !shows(n)))
			[n, o] = [n.parentNode, indexof(n)];
		else if (c && editable(c) && ishtml(c, 'a')) {
			unwrapnode(c);
			return true;
		} else if (island(c)) {
			select2(n, o - 1, n, o);
			deleteselection();
			return true;
		} else if (c && !isblock(c) && !ishtml(c, 'br', 'img'))
			[n, o] = [c, lengthof(c)];
		else
			break;
	}
	if (istext(n) && o !== 0 || isblock(n) && ishtml(kidat(n, o - 1), 'br', 'hr', 'img')) {
		const s = istext(n) ? N.data(idof(n)) : '', pair = o > 1 && /[\udc00-\udfff]/.test(s[o - 1]) && /[\ud800-\udbff]/.test(s[o - 2]);
		select2(n, o, n, o - (pair ? 2 : 1));
		deleteselection();
		return true;
	}
	if (isinline(n))
		return true;
	if (ishtml(n, 'li', 'dt', 'dd') && n === n.parentNode.firstChild && o === 0) {
		for (const i of [...ancestors(n)].filter((x) => ishtml(x, 'li')))
			normalizesub(i);
		const v = recordvalues([n]);
		splitparent([n]);
		restorevalues(v);
		if (ishtml(n, 'dd', 'dt') && !someallows(n))
			n = rename(n, separator);
		fixancestors(n);
		return true;
	}
	let [a, ao] = [n, o];
	for (;;) {
		const c = kidat(a, ao - 1);
		if (island(c) && editorhost(a) && a !== n) {
			dropup(c);
			[a, ao] = [n, o];
		} else if (ao === 0 && a.parentNode)
			[a, ao] = [a.parentNode, indexof(a)];
		else if (c && editable(c) && !shows(c)) {
			drop(c);
			ao--;
		} else
			break;
	}
	if (o === 0 && [...ancestors(n, true)].some((x) => editable(x) && samehost(x, n) && indents(x))) {
		const r = new Range();
		r.setStart(n, 0);
		const leaf = (x) => editable(x) && !kids(x).some(function has(c) { return editable(c) || kids(c).some(has); });
		for (const x of heldtops(blockextend(r), leaf))
			outdentnode(x);
		return true;
	}
	const here = kidat(a, ao), prev = kidat(a, ao - 1);
	if (ishtml(here, 'table'))
		return true;
	if (ishtml(prev, 'table')) {
		select2(a, ao - 1, a, ao);
		return true;
	}
	if (o === 0 && (ishtml(prev, 'hr') || ishtml(prev, 'br') && (ishtml(prev.previousSibling, 'br') || !isinline(prev.previousSibling)))) {
		select2(a, ao - 1, a, ao);
		deleteselection();
		SELECTION.collapse(n, o);
		respellat([n, o]);
		return true;
	}
	const feed = o === 0 && lastfeed(prev), fs = feed ? N.data(idof(feed)) : '';
	if (feed && (/\n\n$/.test(fs) || fs === '\n' && (online(feed, true) === null || ishtml(online(feed, true), 'br')))) {	// (an empty line before the block)
		feed.deleteData(fs.length - 1, 1);
		for (let x = feed; x && !lengthof(x) && !ishost(x); ) {
			const p = x.parentNode;
			drop(x);
			x = isinline(p) && editable(p) ? p : null;
		}
		return true;
	}
	if (ishtml(here, 'li', 'dt', 'dd') && isinline(here.firstChild) && ao !== 0) {
		if (isinline(prev.lastChild) && !ishtml(prev.lastChild, 'br'))
			prev.appendChild(make('br'));
		if (isinline(prev.lastChild))
			prev.appendChild(make('br'));
	}
	if (ishtml(here, 'li', 'dt', 'dd') && ishtml(here.previousSibling, 'li', 'dt', 'dd')) {
		const r = active(), [x, xo, y, yo] = [r.startContainer, r.startOffset, r.endContainer, r.endOffset];
		a = prev;
		select2(a, lengthof(a), here, 0);
		deleteselection();
		if (x.isConnected && y.isConnected)
			SELECTION.setBaseAndExtent(x, Math.min(xo, lengthof(x)), y, Math.min(yo, lengthof(y)));
		return true;
	}
	for (let c; (c = kidat(a, ao - 1)); )
		if (editable(c) && !shows(c)) {
			drop(c);
			ao--;
		} else
			[a, ao] = [c, lengthof(c)];
	select2(a, ao, n, o);
	deleteselection({back: true});
	return true;
}});
const WS = /^[ \t\n\r]+/;
// whether a line comes after n's that what is there can be joined to
function joinable(n) {
	for (let x = n; x && !ishost(x) && !isin(x, TABLEPARTS); x = x.parentNode)
		for (let y = x.nextSibling; y; y = y.nextSibling)
			if (shows(y) && !(ishtml(y, 'br') && extraneous(y)))
				return true;
	return false;
}
// what is not edited, and whatever held only that
function dropup(n) {
	for (let p = n.parentNode; ; n = p, p = n.parentNode) {
		drop(n);
		if (p.firstChild && kids(p).some((k) => shows(k) || island(k)) || ishost(p) || !editable(p) || isin(p, TABLEPARTS))
			return;
	}
}
def('forwarddelete', {keeps: true, action() {
	if (!active().collapsed) {
		deleteselection();
		return true;
	}
	{
		const [n, o] = startof(active()), s = istext(n) ? N.data(idof(n)) : '', w = istext(n) && !keepswhite(n) && WS.exec(s.slice(o));
		if (w && o + w[0].length < s.length && w[0].length > 1 && editable(n) && !keepslines(n) || w && o + w[0].length < s.length && w[0].length > 1 && editable(n) && cs(n.parentNode, 'white-space') === 'pre-line' && (/\n /.test(w[0]) || / \n/.test(w[0]))) {	// (what shows as one space goes as one)
			n.deleteData(o, w[0].length);
			respellat([n, o], true);
			return true;
		}
		if (editable(n) && istext(n) && (w ? o + w[0].length === s.length : o === s.length) && !joinable(n) && !(w && keepslines(n)))
			return true;
	}
	tidy(startof(active()));
	let [n, o] = startof(active());
	for (;;) {
		const x = n.nextSibling, c = kidat(n, o);
		if (o === lengthof(n) && editable(x) && !shows(x))
			drop(x);
		else if (c && editable(c) && !shows(c))
			drop(c);
		else if (!ishost(n) && (o === lengthof(n) && isinline(n) || !shows(n)))
			[n, o] = [n.parentNode, indexof(n) + 1];
		else if (island(c)) {
			select2(n, o, n, o + 1);
			deleteselection();
			return true;
		} else if (c && !isblock(c) && !ishtml(c, 'br', 'img') && !blockprop(c))
			[n, o] = [c, 0];
		else
			break;
	}
	if (istext(n) && o !== lengthof(n)) {
		const s = N.data(idof(n));
		let e = o + (s.codePointAt(o) > 0xffff ? 2 : 1);
		while (e < s.length && /^\p{M}/u.test(s.slice(e)))
			e++;
		// (an empty line before a block: it goes, and the caret into that)
		if (s[o] === '\n' && e === s.length && keepslines(n) && editable(n) && (o ? s[o - 1] === '\n' : online(n, true) === null || ishtml(online(n, true), 'br')) && online(n, false) === null) {
			let b = n;
			while (b.parentNode && isinline(b) && !b.nextSibling && !ishost(b.parentNode))
				b = b.parentNode;
			b = b.nextSibling;
			while (b && !shows(b))
				b = b.nextSibling;
			if (b && isblock(b) && editable(b)) {
				n.deleteData(o, 1);
				for (let x = n; x && !lengthof(x) && !ishost(x); ) {
					const p = x.parentNode;
					drop(x);
					x = isinline(p) && editable(p) ? p : null;
				}
				let t = b;
				while (kidat(t, 0) && editable(kidat(t, 0)) && !isin(kidat(t, 0), VOIDS))
					t = kidat(t, 0);
				SELECTION.collapse(t, 0);
				return true;
			}
		}
		select2(n, o, n, e);
		deleteselection();
		return true;
	}
	if (isinline(n))
		return true;
	const c0 = kidat(n, o);
	if (ishtml(c0, 'br') && extraneous(c0) && !joinable(c0)) {
		if (!kids(n).some((k) => k !== c0 && shows(k)))
			for (let x = n; ishtml(x, 'div') && !x.attributes.length && editable(x) && samehost(x, x.parentNode); ) {
				const p = x.parentNode;
				unwrapnode(x);
				SELECTION.collapse(p, indexof(c0));
				x = p;
			}
		return true;
	}
	if (ishtml(c0, 'br') && collapsedbreak(c0) && online(c0, true) === null && isblock(n) && isblock(c0.nextSibling) && editable(c0.nextSibling) && !ishtml(c0.nextSibling, 'table', 'hr', 'ul', 'ol', 'dl')) {	// (an empty line before a block)
		const b = c0.nextSibling;
		drop(c0);
		SELECTION.collapse(b, 0);
		respellat([b, 0]);
		return true;
	}
	if (ishtml(c0, 'br', 'hr', 'img') && !blockprop(c0)) {
		select2(n, o, n, o + 1);
		deleteselection();
		return true;
	}
	let [b, bo] = [n, o];
	if (c0 && blockprop(c0))
		bo++;
	for (;;) {
		const c = kidat(b, bo);
		let isle = c;	// (what is not edited, though in a list)
		while (isle && isle.nodeType === 1 && isblock(isle) && editable(isle) && isle.firstChild)
			isle = isle.firstChild;
		if (island(isle) && editorhost(b)) {
			dropup(isle);
			if (!b.isConnected)
				[b, bo] = [n, lengthof(n)];
		} else if (bo === lengthof(b) && b.parentNode && !ishost(b))
			[b, bo] = [b.parentNode, indexof(b) + 1];
		else if (c && editable(c) && (!shows(c) || c.nodeType === 1 && isblock(c) && !c.firstChild && !island(c) && !ishtml(c, 'hr', 'table')))
			drop(c);
		else
			break;
	}
	if (ishtml(kidat(b, bo - 1), 'table'))
		return true;
	const here = kidat(b, bo);
	if (ishtml(here, 'table')) {
		select2(b, bo, b, bo + 1);
		return true;
	}
	if (o === lengthof(n) && ishtml(here, 'hr', 'br')) {
		select2(b, bo, b, bo + 1);
		deleteselection();
		SELECTION.collapse(n, o);
		if (n.lastChild)
			respellat([n, lengthof(n)]);
		return true;
	}
	for (let c; (c = kidat(b, bo)); )
		if (editable(c) && !shows(c))
			drop(c);
		else
			[b, bo] = [c, 0];
	select2(n, o, b, bo);
	deleteselection();
	return true;
}});
def('inserthorizontalrule', {rich: true, keeps: true, action() {
	let [a, ao] = startof(active()), [b, bo] = endofrange(active());
	while (ao === 0 && a.parentNode)
		[a, ao] = [a.parentNode, indexof(a)];
	while (b.parentNode && bo === lengthof(b))
		[b, bo] = [b.parentNode, indexof(b) + 1];
	select2(a, ao, b, bo);
	deleteselection({merge: false});
	if (!editorhost(active().startContainer))
		return true;
	steptoparent();
	const hr = make('hr');
	active().insertNode(hr);
	fixancestors(hr);
	aftern(hr);
	return true;
}});
def('inserthtml', {keeps: true, action(v) {
	if (ceof(hostof(active().startContainer)) === 'plaintext-only' && !DESIGNMODE) {
		const t = plaintext(active().startContainer, v);
		return t === '' ? (deleteselection(), true) : COMMANDS.inserttext.action(t);
	}
	deleteselection();
	const r = active();
	if (!editorhost(r.startContainer))
		return true;
	const f = r.createContextualFragment(v), last = f.lastChild;
	if (!last)
		return true;
	const all = N.descendants(idof(f), 'name', '*').map(wrap);
	const [n, o] = startof(r);
	if (isblock(n))
		for (const c of kids(n).slice(o))
			if (editable(c) && blockprop(c))
				drop(c);
	for (const x of all)	// (a <span> that says nothing)
		if (ishtml(x, 'span') && !x.attributes.length && x.parentNode)
			unwrapnode(x);
	const end = placein(f);
	for (const x of all)
		if (x.isConnected)
			fixancestors(x);
	if (end && end.parentNode) {
		let t = end;
		while (t.lastChild && !isin(t, REPLACED) && editable(t) && !island(t))
			t = t.lastChild;
		istext(t) ? SELECTION.collapse(t, lengthof(t)) : aftern(t);
	}
	return true;
}});
// what v is as text, to be put where n is
function plaintext(n, v) {
	const f = active().createContextualFragment(v), pre = keepslines(istext(n) ? n : {parentNode: n});
	let s = '', due = false;	// (a line to begin before what comes next)
	const put = (t) => {
		if (t === '')
			return;
		if (due && s !== '' && !s.endsWith('\n'))
			s += '\n';
		due = false;
		s += t;
	};
	(function walk(p, kept) {
		for (const c of kids(p))
			if (istext(c)) {
				const d = N.data(idof(c));
				put(kept ? d : due && /^\s*$/.test(d) ? '' : d.replace(/[ \t\r\n]+/g, ' '));
			} else if (c.nodeType === 1 && !ishtml(c, 'script', 'style', 'noscript', 'noframes', 'template', 'title', 'head', 'textarea', 'select')) {
				if (ishtml(c, 'br')) {
					s += '\n';
					due = false;
					continue;
				}
				const b = isblock(c);
				due = due || b;
				walk(c, kept || ishtml(c, 'pre', 'listing', 'xmp'));
				due = due || b;
			}
	})(f, false);
	return pre ? s : s.replace(/^\n+$/, '\n');
}
// element x cut in two at the point, or at an end of it not: where between
function cutat(x, n, o) {
	const p = x.parentNode, r = new Range();
	r.setStart(n, o);
	r.setEnd(x, lengthof(x));
	const after = r.extractContents(), empty = (e) => !e.textContent && !e.querySelector('img, br, input, canvas, video, object, iframe, hr');
	let k = indexof(x) + 1;
	if (!empty(after)) {
		const w = x.cloneNode(false);
		w.removeAttribute('id');
		w.appendChild(after);
		p.insertBefore(w, x.nextSibling);
	}
	if (empty(x)) {
		drop(x);
		k--;
	}
	return [p, k];
}
// f put at the caret as browsers put it: out of the inline elements that
// style what is there, its first paragraph going on from the text before
// and its last going on into the text after.  The last node put in.
function placein(f) {
	let [n, o] = startof(active());
	const held = placeholder(n, o);
	let out = null;
	for (let x = istext(n) ? n.parentNode : n; x && isinline(x) && editable(x) && !ishost(x) && samehost(x, x.parentNode); x = x.parentNode) {
		if (ishtml(x, 'a'))
			break;
		if (simplemodifiable(x) || ishtml(x, 'b', 'i', 'u', 's', 'em', 'strong', 'strike', 'sub', 'sup', 'font', 'span', 'code', 'tt', 'big', 'small'))
			out = x;
	}
	if (out)
		[n, o] = cutat(out, n, o);
	if (istext(n)) {
		const t = n;
		if (o && o < lengthof(t))
			t.splitText(o);
		[n, o] = [t.parentNode, indexof(t) + (o ? 1 : 0)];
	}
	const put = (l) => {	// at the point
		const at = kidat(n, o);
		for (const x of l)
			n.insertBefore(x, at);
		o += l.length;
		return l[l.length - 1];
	};
	const solid = (x) => istext(x) ? !/^[ \t\n\r]*$/.test(N.data(idof(x))) : x.nodeType === 1;
	while (kids(f).length === 1 && ishtml(f.firstChild, 'div') && !f.firstChild.attributes.length && kids(f.firstChild).some(isblock))
		unwrapnode(f.firstChild);
	if (kids(f).some(isblock))
		for (const x of kids(f))
			if (!solid(x) && (!x.previousSibling || !x.nextSibling || isblock(x.previousSibling) || isblock(x.nextSibling)))
				drop(x);
	if (!f.firstChild)
		return null;
	const top = kids(f), bk = blockof(n), inner = !ishost(bk) && editable(bk) && samehost(bk, bk.parentNode) && !isin(bk, TABLEPARTS);
	const li = inner && ishtml(bk, 'li') && (islist(bk.parentNode) || ishtml(bk.parentNode, 'dir')) ? bk : null, text = kids(bk).some((k) => shows(k) && !ishtml(k, 'br'));
	const plain = (x) => ishtml(x, 'p', 'div', 'pre', 'address') && !kids(x).some(isblock);	// (one whose text can go on in another)
	const open = (k, back) => { for (let x = kidat(n, back ? k - 1 : k); x; x = back ? x.previousSibling : x.nextSibling) if (shows(x) || ishtml(x, 'br')) return isblock(x) || ishtml(x, 'br'); return true; };
	if (!top.some(isblock)) {
		if (istext(held) && held.isConnected) {	// (a line feed that held the line open)
			held.deleteData(lengthof(held) - 1, 1);
			if (ishtml(top[top.length - 1], 'br'))
				top.push(make('br'));
			if (!lengthof(held)) {
				const k = indexof(held);
				if (held.parentNode === n && k < o)
					o--;
				drop(held);
			}
		}
		const x = put(top), next = x.nextSibling;
		if (istext(top[0].previousSibling))
			respell(top[0].previousSibling, lengthof(top[0].previousSibling));
		if (ishtml(next, 'br') && top.some(shows) && !ishtml(x, 'br') && extraneous(next) && online(next, false) === null)
			drop(next);
		if (isblock(n) && !kids(n).some(shows))
			n.appendChild(make('br'));
		return x;
	}
	const heads = plain(top[0]) || !isblock(top[0]), tails = plain(top[top.length - 1]) || !isblock(top[top.length - 1]);
	if (li && !text && !islist(top[0]) || (li || ishtml(bk, 'div')) && inner && text && !heads && !tails && n === bk && !(li && islist(top[0]))) {	// (nothing to go on in either)
		if (!text)
			for (const x of kids(bk))
				if (!shows(x) || ishtml(x, 'br'))
					drop(x);
		o = Math.min(o, lengthof(bk));
		return put(top);
	}
	if (li && top.length === 1 && islist(top[0])) {
		const items = kids(top[0]), empty = !kids(li).some((k) => shows(k) && !ishtml(k, 'br'));
		const [p, k] = empty ? [li.parentNode, indexof(li)] : cutat(li, n, o);
		if (empty)
			drop(li);
		[n, o] = [p, k];
		return put(items);
	}
	const lone = top.length === 1 && plain(top[0]);
	if (lone && (text || !ishtml(bk, 'p', 'div', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6') || !inner) && !(n === bk && !text)) {
		const l = kids(top[0]);
		if (!l.length)
			return null;
		if (ishtml(kidat(n, o), 'br') && open(o, true) && collapsedbreak(kidat(n, o)))
			drop(kidat(n, o));
		return put(l);
	}
	if (!inner || n !== bk || !ishtml(bk, 'p', 'div', 'pre', 'address', 'li', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6')) {
		const x = put(top);
		const next = x.nextSibling;
		if (ishtml(next, 'br') && isblock(x) && extraneous(next) && collapsedbreak(next) && isblock(x))
			drop(next);
		if (isblock(n) && !kids(n).some(shows))
			n.appendChild(make('br'));
		return x;
	}
	if (!text && !li) {	// (an empty paragraph: it was for this)
		[n, o] = [bk.parentNode, indexof(bk)];
		drop(bk);
		return put(top);
	}
	const before0 = !open(o, true) || kids(bk).slice(0, o).some(shows), after0 = kids(bk).slice(o).some((k) => shows(k) && !ishtml(k, 'br'));
	let end = top[top.length - 1];
	const first = [];
	if (before0)	// the first line goes on from what is before
		if (plain(top[0])) {
			first.push(...kids(top[0]));
			drop(top.shift());
		} else
			while (top.length && !isblock(top[0]))
				first.push(top.shift());
	const final = [];
	if (after0 && top.length)
		if (plain(top[top.length - 1])) {
			final.push(...kids(top[top.length - 1]));
			drop(top.pop());
		} else
			while (top.length && !isblock(top[top.length - 1]))
				final.unshift(top.pop());
	if (first.length)
		end = put(first);
	const r = new Range();
	r.setStart(n, o);
	r.setEnd(bk, lengthof(bk));
	const cut = r.extractContents();
	let tail = null;
	if (after0) {
		tail = bk.cloneNode(false);
		tail.removeAttribute('id');
		tail.appendChild(cut);
		bk.parentNode.insertBefore(tail, bk.nextSibling);
	}
	[n, o] = [bk.parentNode, indexof(bk) + 1];
	if (top.length)
		end = put(top);
	if (final.length) {
		for (const x of final.slice().reverse())
			tail.insertBefore(x, tail.firstChild);
		end = final[final.length - 1];
	}
	if (!before0 && !first.length)
		drop(bk);
	return end;
}
def('insertimage', {rich: true, keeps: true, action(v) {
	if (v === '')
		return false;
	deleteselection();
	const r = active(), n = r.startContainer;
	if (!editorhost(n))
		return true;
	if (isblock(n) && lengthof(n) === 1 && ishtml(n.firstChild, 'br') && r.startOffset === 0)
		drop(n.firstChild);
	const img = make('img');
	img.setAttribute('src', v);
	active().insertNode(img);
	if (istext(img.previousSibling))
		respell(img.previousSibling, lengthof(img.previousSibling));
	aftern(img);
	return true;
}});
def('insertlinebreak', {keeps: true, action() {
	if (active().collapsed) {
		const next = recordovers(), done = breakline();
		if (next.length && active().collapsed)
			restorestates(next);
		return done;
	}
	return breakline();
}});
// An element of text alone that is shown: it holds no <br> and is not split: a line
// feed there, where one shows, and a second after the last text.
function rawline() {
	let [t, o] = startof(active());
	const e = istext(t) ? t.parentNode : t;
	if (!ishtml(e, 'title', 'style', 'script') || !editable(e) || cs(e, 'display') === 'none')
		return false;
	if (!keepslines({parentNode: e}))
		return true;
	if (!istext(t)) {
		const a = kidat(t, o - 1), b = kidat(t, o);
		if (istext(a))
			[t, o] = [a, lengthof(a)];
		else if (istext(b))
			[t, o] = [b, 0];
		else {
			const x = EDITED.createTextNode('');
			t.insertBefore(x, b || null);
			[t, o] = [x, 0];
		}
	}
	t.insertData(o, o === lengthof(t) && !t.nextSibling && !t.data.endsWith('\n') ? '\n\n' : '\n');
	SELECTION.collapse(t, o + 1);
	return true;
}
function breakline() {
	const some = !active().collapsed;
	deleteselection({strip: false, front: true});
	if (rawline())
		return true;
	const n = active().startContainer;
	if (!editorhost(n) || !mayhold(n.nodeType === 1 ? n : n.parentNode, 'br'))
		return true;
	if (keepslines(n.nodeType === 1 ? {parentNode: n} : n) && !barepre(n)) {	// (a line there ends in a line feed)
		let [t, o] = startof(active());
		if (!istext(t)) {
			const a = kidat(t, o - 1), b = kidat(t, o);
			if (ishtml(b, 'br') && !b.nextSibling && !shows(b))
				drop(b);
			if (istext(a))
				[t, o] = [a, lengthof(a)];
			else if (istext(b))
				[t, o] = [b, 0];
			else {
				const x = EDITED.createTextNode('');
				t.insertBefore(x, kidat(t, o));
				[t, o] = [x, 0];
			}
		}
		t.insertData(o, '\n');
		const last = o + 1 === lengthof(t) && !linetext(t, false) && (() => {	// (nothing after it in its block)
			for (let x = t; ; x = x.parentNode) {
				for (let y = x.nextSibling; y; y = y.nextSibling)
					if (shows(y) || ishtml(y, 'br'))
						return isblock(y);
				if (ishost(x.parentNode) || isblock(x.parentNode))
					return true;
			}
		})();
		if (last)
			t.parentNode.insertBefore(make('br'), t.nextSibling);
		SELECTION.collapse(t, o + 1);
		return true;
	}
	steptoparent();
	const br = make('br');
	active().insertNode(br);
	for (const [t, start] of [[br.previousSibling, false], [br.nextSibling, true]])
		if (istext(t) && !lengthof(t))
			drop(t);
		else if (start && istext(t))
			respell(t, 0);
		else
			endtext(t, start);
	aftern(br);
	if (collapsedbreak(br) || !br.nextSibling && ishost(br.parentNode) && cs(br.parentNode, 'display') === 'inline')	// (the last in a host in a line: what is after that is no line of its)
		br.parentNode.insertBefore(make('br'), br.nextSibling), aftern(br);
	else if (some && br.nextSibling && isinline(br.nextSibling)) {	// (what is typed next is as what it comes before)
		let t = br.nextSibling;
		while (t.firstChild && isinline(t) && editable(t))
			t = t.firstChild;
		if (istext(t) && editable(t))
			SELECTION.collapse(t, 0);
	}
	return true;
}
def('insertparagraph', {keeps: true, action() {
	const some = !active().collapsed;
	let next = some ? [] : recordovers();
	const done = splitparagraph(some, (l) => next = l), r = active();
	if (!r || !r.collapsed)
		return done;
	let n = r.startContainer;	// (what is typed there is as the text it begins with)
	while (n.nodeType === 1 && kidat(n, n === r.startContainer ? r.startOffset : 0) && isinline(kidat(n, n === r.startContainer ? r.startOffset : 0)) && editable(kidat(n, n === r.startContainer ? r.startOffset : 0)))
		n = kidat(n, n === r.startContainer ? r.startOffset : 0);
	if (n !== r.startContainer && (istext(n) || ishtml(n, 'br') && n.parentNode !== r.startContainer))
		istext(n) ? SELECTION.collapse(n, 0) : SELECTION.collapse(n.parentNode, indexof(n));
	if (next.length)
		restorestates(next);
	return done;
}});
function splitparagraph(some, keep) {
	deleteselection();
	if (some) {
		baredivs();
		keep(recordovers());
	}
	let r = active();
	if (!editorhost(r.startContainer))
		return true;
	if (rawline())
		return true;
	let [n, o] = startof(r);
	let held0 = [];	// the inline elements the caret is in, inmost first
	for (let x = istext(n) ? n.parentNode : n; x && isinline(x) && editable(x) && ishtml(x); x = x.parentNode)
		if (ishtml(x, 'a'))
			held0 = [];	// (but those a link is in)
		else if (!isin(x, VOIDS) && !isin(x, REPLACED) && !(ishtml(x, 'span') && !x.attributes.length))
			held0.push(x);
	if (istext(n) && o !== 0 && o !== lengthof(n))
		n.splitText(o);
	if (istext(n) && o === lengthof(n))
		[n, o] = [n.parentNode, indexof(n) + 1];
	if (n.nodeType === 3 || n.nodeType === 8 || n.nodeType === 4)
		[n, o] = [n.parentNode, indexof(n)];
	const host = hostof(n);	// (one that is in a line, or may have no blocks: a line break)
	if (host !== EDITED.documentElement && (!mayhold(host, separator) || !/^(block|flow-root|list-item|flex|grid|table|table-cell|table-caption)$/.test(cs(host, 'display')))) {
		let p = n;
		while (p !== host && !/^(block|flow-root|list-item)$/.test(cs(p, 'display')))
			p = p.parentNode;
		if (p === host)
			return COMMANDS.insertlinebreak.action('');
	}
	SELECTION.collapse(n, o);
	let c = n;
	// (an item of a flex container or a grid is a block, whatever it is)
	const item = [...ancestors(n, true)].find((x) => x.nodeType === 1 && editable(x) && samehost(x, n) && !single(x) && isblock(x) && x.parentNode !== host && x.parentNode.nodeType === 1 && /(flex|grid)$/.test(cs(x.parentNode, 'display')));
	while (!single(c) && c !== item && editable(c.parentNode) && samehost(n, c.parentNode))
		c = c.parentNode;
	if (editable(c) && samehost(c, n) && ishtml(c, 'p', 'div')) {
		let u = c;
		while (!ishtml(u, 'dd', 'dt', 'li') && editable(u.parentNode))
			u = u.parentNode;
		if (ishtml(u, 'dd', 'dt', 'li'))
			c = u;
	}
	if (!editable(c) || !samehost(c, n) || !single(c) && c !== item) {
		const tag = separator, l = held(blockextend(active()), (x) => mayhold('p', x)).slice(0, 1);
		if (!l.length) {
			if (!mayhold(active().startContainer, tag))
				return true;
			c = make(tag);
			active().insertNode(c);
			c.appendChild(make('br'));
			SELECTION.collapse(c, 0);
			return true;
		}
		while (l[l.length - 1].nextSibling && mayhold('p', l[l.length - 1].nextSibling))
			l.push(l[l.length - 1].nextSibling);
		c = wraplist(l, undefined, () => make(tag), l.length > 1);
		if (!c)
			return true;
	}
	if (ishtml(c, 'address', 'listing', 'pre')) {
		let br = make('br');
		active().insertNode(br);
		SELECTION.collapse(n, o + 1);
		let last = c;
		while (last.lastChild)
			last = last.lastChild;
		if (last === br)
			active().insertNode(make('br'));
		return true;
	}
	if (ishtml(c, 'li', 'dt', 'dd') && (!c.firstChild || lengthof(c) === 1 && ishtml(c.firstChild, 'br'))) {
		splitparent([c]);
		if (!c.firstChild)
			c.appendChild(make('br'));
		if (ishtml(c, 'dd', 'dt') && !someallows(c))
			c = rename(c, separator);
		fixancestors(c);
		return true;
	}
	if (held0.some((x) => x === c || x.contains(c)))
		held0 = held0.slice(0, held0.findIndex((x) => x === c || x.contains(c)));
	const line = new Range();
	line.setStart(...startof(active()));
	line.setEnd(c, lengthof(c));
	for (;;) {
		const [a, ao] = startof(line);
		if (isprohibited(a) || !a.parentNode || a === c)
			break;
		if (ao === 0)
			line.setStart(a.parentNode, indexof(a));
		else if (ao === lengthof(a))
			line.setStart(a.parentNode, indexof(a) + 1);
		else
			break;
	}
	const inline = held(line), end = !inline.length && !istext(line.startContainer) || inline.length === 1 && ishtml(inline[0], 'br');
	const name = end && isin(c, HEADINGS) ? separator : end && ishtml(c, 'dt') ? 'dd' : end && ishtml(c, 'dd') ? 'dt' : c.localName;
	let d = make(name);
	for (const a of [...c.attributes])
		if (a.name !== 'id')
			d.setAttributeNS(a.namespaceURI, a.name, a.value);
	c.parentNode.insertBefore(d, c.nextSibling);
	const f = line.extractContents(), was = new Set(inline);
	for (const i of N.descendants(idof(f), 'name', '*'))
		if (!was.has(wrap(i)))
			wrap(i).removeAttribute('id');
	d.appendChild(f);
	while (isprohibited(c.lastChild))
		c = c.lastChild;
	while (isprohibited(d.lastChild))
		d = d.lastChild;
	let e = c, g = d;	// (the text either side of the split)
	while (e.lastChild)
		e = e.lastChild;
	while (g.firstChild)
		g = g.firstChild;
	endtext(e, false);
	endtext(g, true);
	for (const x of [c, d]) {
		if (!kids(x).some(shows))
			x.appendChild(make('br'));
		// (a line left empty is still in the inline elements it was in)
		const br = x.lastChild;
		if (!some && held0.length && ishtml(br, 'br') && !kids(x).some((k) => k !== br && (shows(k) || k.nodeType === 1 && k.textContent))) {
			for (const k of kids(x))
				if (k !== br)
					drop(k);
			let at = x;
			for (const h of held0.reverse()) {
				const w = h.cloneNode(false);
				w.removeAttribute('id');
				at.insertBefore(w, br.parentNode === at ? br : null);
				at = w;
			}
			held0.reverse();
			at.appendChild(br);
		}
	}
	if (/^inline/.test(cs(c, 'display')) && c.parentNode === host && ishtml(c, 'p', 'div'))	// (no paragraphs of their own, else)
		for (const x of [c, d]) {
			const w = make(separator);
			before(w, x);
			endof(x, w);
		}
	SELECTION.collapse(d, 0);
	return true;
}
// what holds an empty line open at the point: a <br> with nothing after it
// on the line or in its block, or the line feed the text there ends in
function placeholder(n, o) {
	let br = null;
	if (istext(n)) {
		const s = N.data(idof(n));
		if (o === lengthof(n) - 1 && s[o] === '\n' && keepslines(n) && (o ? s[o - 1] === '\n' : online(n, true) === null || ishtml(online(n, true), 'br')) && online(n, false) === null)
			return n;
		br = o === lengthof(n) && s.endsWith('\n') && keepslines(n) ? n.nextSibling : null;
		return ishtml(br, 'br') && editable(br) && online(br, false) === null ? br : null;
	}
	br = kidat(n, o);
	if (!ishtml(br, 'br') || !editable(br) || online(br, false) !== null)
		return null;
	const b = online(br, true);
	return ishtml(b, 'br') || istext(b) && keepslines(b) && N.data(idof(b)).endsWith('\n') ? br : null;
}
let linked = null;	// where text typed over a selection in a link ended: more there is in it
let whole = false;	// (what is inserted is put in as it is, its lines too: paste)
def('inserttext', {action(v) {
	const some = !active().collapsed, at = active().startContainer;
	const inlink = some ? [...ancestors(active().commonAncestorContainer, true)].some((n) => ishtml(n, 'a')) : (ishtml(at, 'a') || linked !== null && linked[0] === at && linked[1] === active().startOffset);
	linked = null;
	let held = false;	// (the text taken out was before a <br> that nothing came after: it stays)
	if (some) {
		const [n, o] = endofrange(active()), x = istext(n) ? o === lengthof(n) ? n.nextSibling : null : kidat(n, o);
		held = ishtml(x, 'br') && collapsedbreak(x);
	}
	deleteselection({strip: false});
	if (some)
		for (const a of [...ancestors(active().startContainer, true)])	// (a link all taken out is no link to go on with)
			if (ishtml(a, 'a') && editable(a) && !a.textContent)
				unwrapnode(a);
	if (!editorhost(active().startContainer))
		return true;
	if (v.length > 1 && /[\n ]/.test(v) && !whole) {	// (a run of letters is as each of them)
		for (const t of v.match(/[\n ]|[^\n ]+/g))
			COMMANDS.inserttext.action(t);
		return true;
	}
	if (v === '')
		return true;
	if (v === '\n' && !whole)
		return ceof(hostof(active().startContainer)) === 'plaintext-only' ? COMMANDS.insertlinebreak.action('') : COMMANDS.insertparagraph.action('');
	let [n, o] = startof(active());
	const a = kidat(n, o - 1), b = kidat(n, o);
	if (istext(a))
		[n, o] = [a, lengthof(a)];
	else if (istext(b))
		[n, o] = [b, 0];
	// at the end of a link, or its start: what is typed is no part of it
	// (but for its bold and the like)
	let left = false;
	const kept = [], beside = (x, k) => { do x = k ? x.nextSibling : x.previousSibling; while (istext(x) && !lengthof(x)); return x; };
	for (const k of istext(n) ? [lengthof(n), 0] : []) {
		if (o !== k || !lengthof(n) || (inlink || some && !k))	// (what takes the place of its letters is in it)
			continue;
		let l = n;
		while (l.parentNode && isinline(l.parentNode) && editable(l.parentNode) && !ishtml(l, 'a') && !beside(l, k))
			l = l.parentNode;
		if (ishtml(l, 'a') && l.hasAttribute('href')) {
			const x = beside(l, k);
			left = true;
			for (const c of STATED)
				if (c !== 'underline' && ACTIVATED[c].includes(valueat(n, c)) && !ACTIVATED[c].includes(valueat(l, c)))
					kept.push([c, true]);
			[n, o] = istext(x) ? [x, k ? 0 : lengthof(x)] : [l.parentNode, indexof(l) + (k ? 1 : 0)];
			break;
		}
	}
	const hole = some ? null : placeholder(n, o);
	const overrides = [...kept, ...recordovers().filter(([c]) => !left || c !== 'createlink' && !(some && /^(underline|forecolor)$/.test(c)))];
	SELECTION.collapse(n, o);
	tidy([n, o]);
	[n, o] = startof(active());
	if (istext(n)) {
		n.insertData(o, v);
		select2(n, o, n, o + v.length);
	} else {
		if (lengthof(n) === 1 && collapsedbreak(n.firstChild) && !held) {
			drop(n.firstChild);
			SELECTION.collapse(n, 0);
		}
		const t = EDITED.createTextNode(v);
		active().insertNode(t);
		select2(t, 0, t, v.length);
	}
	if (istext(hole))
		hole.deleteData(lengthof(hole) - 1, 1);
	else if (hole)
		drop(hole);
	restorestates(overrides);
	respellat(startof(active()), true);
	respellat(endofrange(active()), true);
	SELECTION.collapseToEnd();
	if (inlink)
		linked = startof(active());
	return true;
}});
def('defaultparagraphseparator', {flag: true, action(v) { v = lowascii(v); if (v !== 'div' && v !== 'p') return false; separator = v; return true; }, value: () => separator});
for (const c of ['cut', 'copy', 'paste'])
	def(c, {any: true, action: () => clipcommand(c, 0, outerhost2())});
for (const [c, l] of [['undo', UNDO], ['redo', REDO]])
	def(c, {any: true, action() {
		const h = outerhost2();
		if (!h || !rework(l, idof(h)))
			return false;
		told(h, c === 'undo' ? 'historyUndo' : 'historyRedo', null);
		return true;
	}});
const outerhost2 = () => { const r = active(); return r && enabled('delete') ? outerhost(r) : null; };
def('selectall', {any: true, action() {
	const t = EDITED.body || EDITED.documentElement, f = SELECTION.focusNode, h = f && hostof(f);
	t ? SELECTION.selectAllChildren(h && h !== EDITED.documentElement ? h : t) : SELECTION.removeAllRanges();
	return true;
}});
def('stylewithcss', {flag: true, action(v) { csswith = lowascii(v) !== 'false'; return true; }, state: () => csswith});
def('usecss', {flag: true, action(v) { csswith = lowascii(v) === 'false'; return true; }});

const INPUTTYPE = {backcolor: 'formatBackColor', bold: 'formatBold', createlink: 'insertLink', unlink: '', fontname: 'formatFontName', fontsize: '', forecolor: 'formatFontColor', hilitecolor: 'formatBackColor',
	italic: 'formatItalic', removeformat: 'formatRemove', strikethrough: 'formatStrikeThrough', superscript: 'formatSuperscript', subscript: 'formatSubscript', underline: 'formatUnderline', delete: 'deleteContentBackward', forwarddelete: 'deleteContentForward',
	formatblock: '', indent: 'formatIndent', inserthorizontalrule: 'insertHorizontalRule', inserthtml: 'insertHTML', insertimage: '', insertlinebreak: 'insertLineBreak', insertorderedlist: 'insertOrderedList',
	insertparagraph: 'insertParagraph', inserttext: 'insertText', insertunorderedlist: 'insertUnorderedList', justifycenter: 'formatJustifyCenter', justifyfull: 'formatJustifyFull',
	justifyleft: 'formatJustifyLeft', justifyright: 'formatJustifyRight', outdent: 'formatOutdent'};

const supported = (c) => Object.hasOwn(COMMANDS, c);
function enabled(c) {
	if (!supported(c))
		return false;
	if (infield() && !COMMANDS[c].flag)
		return fieldcan(infield(), c);
	const r = active();
	if (c === 'copy' || c === 'cut')
		return !!r && !r.collapsed && (c === 'copy' || !!outerhost2());
	if (c === 'paste')
		return !!outerhost2();
	if (c === 'undo' || c === 'redo') {
		const h = outerhost2();
		return !!h && !!lastundo(c === 'undo' ? UNDO : REDO, idof(h));
	}
	if (COMMANDS[c].any)
		return true;
	if (!r)
		return false;
	const h = outerhost(r), s = editorhost(r.startContainer), e = editorhost(r.endContainer);
	if (!s && !e ? !(COMMANDS[c].flag && h) : !(s && e) && !(h && (s || COMMANDS[c].flag)))
		return false;
	if (h && someinert() && inertat(idof(SELECTION.anchorNode)))	// (as good as not there: HTML 6.3)
		return false;
	return !!h && !(COMMANDS[c].rich && s && ceof(hostof(r.startContainer)) === 'plaintext-only');
}
const someinert = () => EDITED.querySelector('[inert]') !== null;
// an end of the selection in something inert put outside it
function offinert() {
	const r = active(), top = (n) => { let t = null; for (const a of ancestors(n, true)) { if (ishost(a)) break; if (a.nodeType === 1 && inertat(idof(a))) t = a; } return t; };
	const s = top(r.startContainer), e = top(r.endContainer);
	if (s && s !== e)
		SELECTION.setBaseAndExtent(s.parentNode, indexof(s) + 1, r.endContainer, r.endOffset);
	else if (e && s !== e)
		SELECTION.setBaseAndExtent(r.startContainer, r.startOffset, e.parentNode, indexof(e));
}
function outerhost(r) {	// the host that both the range's ends are in
	for (const a of ancestors(r.startContainer, true))
		if (ishost(a) && a.contains(r.endContainer))
			return a;
	return null;
}
const isflag = (c) => COMMANDS[c].any || COMMANDS[c].flag, inselection = (c) => isflag(c) || !!active();
const state = (c) => { if (!supported(c) || !COMMANDS[c].state || !inselection(c)) return false; const o = isflag(c) ? null : stateover(c); return o !== null ? o : COMMANDS[c].state(); };
const indeterm = (c) => supported(c) && !!COMMANDS[c].indeterm && inselection(c) && COMMANDS[c].indeterm();
function value(c) {
	if (!supported(c) || !COMMANDS[c].value || !inselection(c))
		return '';
	const o = isflag(c) ? null : valueover(c);
	return o === null ? COMMANDS[c].value() : c === 'fontsize' ? legacyfont(px(o)) : o;
}
// the caret at the end of the text before it rather than between elements,
// so that what is typed is as that is
function settle() {
	const r = active();
	if (!r || !r.collapsed)
		return;
	const p = furthest(prevpoint, startof(r));
	if (istext(p[0]) && editable(p[0]) && p[0] !== r.startContainer && p[1] > 0)
		SELECTION.collapse(...p);
	else if (!istext(r.startContainer)) {	// (or at the start of what comes after it)
		const q = furthest(nextpoint, startof(r));
		if (istext(q[0]) && q[1] === 0 && editable(q[0]))
			SELECTION.collapse(...q);
	}
}
let within = 0;	// (a command's own events may ask for another)
// What a list to choose from holds is not text to be edited, though a
// script can select it: a selection's end in one is put outside it.
// null: nothing in the way; true: all of it is in one, and stays; false:
// one was all that was selected, and has been taken out.
const CHOICES = new Set(['select', 'optgroup', 'option']);
function keepchoices() {
	const r = active(), within = (n) => {
		let c = null;
		for (; n && n.nodeType !== 9; n = n.parentNode)
			if (n.nodeType === 1 && CHOICES.has(n.localName) && n.namespaceURI === HTMLNS)
				c = n;
		return c;
	};
	const a = within(r.startContainer), b = within(r.endContainer);
	if (!a && !b) {
		const n = r.startContainer.childNodes[r.startOffset];
		if (n && within(n) === n && r.startContainer === r.endContainer && r.endOffset === r.startOffset + 1) {
			SELECTION.collapse(r.startContainer, r.startOffset);
			drop(n);
			return false;
		}
		return null;
	}
	if (a === b || a && !editable(a) || b && !editable(b))
		return true;
	let end = [r.endContainer, r.endOffset];
	if (b) {	// (at the end of what is before it: nothing after that is joined to anything)
		let n = b.previousSibling;
		while (n && n.lastChild && !within(n))
			n = n.lastChild;
		end = n && n.nodeType === 3 ? [n, n.data.length] : [b.parentNode, indexof(b)];
	}
	SELECTION.setBaseAndExtent(a ? a.parentNode : r.startContainer, a ? indexof(a) + 1 : r.startOffset, ...end);
	return null;
}
// the caret, given inside void element n, where what is typed goes: at the
// end of the text before it, empty inline elements passed over
function beforevoid(n) {
	const shown = /^(img|input)$/.test(n.localName);	// (a space before one is seen)
	let to = n;
	for (let m = n.localName === 'hr' ? null : n.previousSibling; m; m = m.previousSibling) {
		if (m.nodeType === 3 ? shown && m.data || /[^ \t\n\r\f]/.test(m.data) : m.nodeType === 1 && m.textContent) {
			while (m && m.nodeType === 1 && isinline(m) && editable(m))
				m = m.lastChild;
			if (m && m.nodeType === 3 && m.data)
				return SELECTION.collapse(m, m.data.length);
			break;
		}
		if (m.nodeType === 1 && (!isinline(m) || isin(m, VOIDS) || m.querySelector('img, br, input')))
			break;
		if (m.nodeType === 1 && !/^(br|input)$/.test(n.localName))
			to = m;
	}
	SELECTION.collapse(to.parentNode, indexof(to));
}
// where Enter was pressed cannot be made two of: true: a line break is
// what goes there (a table has one caption, a fieldset one legend); a
// caret in what is drawn whole, or between a table's cells, is put before it
const WHOLES = new Set(['select', 'optgroup', 'option', 'iframe', 'meter', 'progress', 'audio', 'video', 'object', 'canvas', 'table', 'thead', 'tbody', 'tfoot', 'tr', 'col', 'colgroup']);
function unsplit() {
	let whole = null;
	for (let n = active().startContainer; n && n.nodeType !== 9 && editable(n); n = n.parentNode) {
		if (n.nodeType !== 1 || n.namespaceURI !== HTMLNS)
			continue;
		if (/^(button|caption|legend)$/.test(n.localName) && !whole)
			return true;
		if (/^(td|th)$/.test(n.localName) || n === hostof(n))
			break;
		if (WHOLES.has(n.localName) && (whole || n === active().startContainer || !/^(table|thead|tbody|tfoot|tr|col|colgroup)$/.test(n.localName)))
			whole = n;
	}
	if (whole && whole.parentNode)
		SELECTION.collapse(whole.parentNode, indexof(whole));
	return false;
}
function act(c, v) {	// (nothing told of it)
	const cmd = COMMANDS[c], overrides = cmd.keeps ? recordovers() : null;
	within++;
	const at = active() && active().startContainer;	// (nothing goes in an element that holds nothing)
	if (at && active().collapsed && /^insert/.test(c) && isin(at, VOIDS) && editable(at))
		beforevoid(at);
	if (c === 'insertparagraph' && at && active().collapsed && unsplit())
		return within--, act('insertlinebreak', v);
	bare = null;
	try {
		if (at && /^insert|delete$/.test(c)) {
			const kept = keepchoices();
			if (kept !== null && (kept || /delete$/.test(c)))
				return !kept;
		}
		const done = cmd.action(v);
		if (/delete$/.test(c)) {
			baredivs();
			const next = recordovers();
			settle();
			if (next.length && active() && active().collapsed)
				restorestates(next);
		}
		if (overrides && overrides.length && active() && active().collapsed)
			restorestates(overrides);
		return done;
	} finally {
		within--;
	}
}
function exec(c, v) {
	if (!supported(c) || within > 4)
		return false;
	const cmd = COMMANDS[c];
	if (infield() && !cmd.flag)
		return fieldcmd(infield(), c, v);
	if (cmd.any)
		return cmd.action(v);
	if (!enabled(c))
		return false;
	if (cmd.flag)
		return cmd.action(v);
	if (someinert())
		offinert();
	const host = outerhost(active()), gen = N.gen(), shape = () => host.innerHTML, was = shape();
	const did = keepundo(host, () => act(c, v));
	// (a style's command says it was given, whether or not anything changed)
	const says = /^(?:(?:back|hilite|fore)color|fontname|unlink|insertimage|(?:in|out)dent|justify\w+)$/.test(c) ||
		c === 'formatblock' && v !== '' || c === 'fontsize' && /^\s*[+-]?\d/.test(v);
	if (says && host.isConnected || did && gen !== N.gen() && was !== shape()) {
		const colour = /color$/.test(c) ? saycolour(v) : null;
		told(host, INPUTTYPE[c] ?? '', colour ?? (/^(inserttext|fontname)$/.test(c) ? v : null));
	}
	return did;
}
const told = (host, inputType, data, dataTransfer = null) => fire(host, 'input', {bubbles: true, composed: true, inputType, data, dataTransfer}, InputEvent);
function cut() {
	const h = outerhost(active());
	keepundo(h, () => act('delete', ''));
	told(h, 'deleteByCut', null);
}
function paste(text, html, store, tell = false) {
	const h = outerhost(active()), only = ceof(hostof(active().startContainer)) === 'plaintext-only', plain = only || html === null;
	if (tell) {
		store.mode = 'ro';
		const r = SELECTION.getRangeAt(0), e = trusted(new InputEvent('beforeinput', {bubbles: true, cancelable: true, composed: true, inputType: 'insertFromPaste',
			data: only ? text : null, dataTransfer: only ? null : new DataTransfer(KEY, store)}));
		TARGETS.set(e, [new StaticRange(r)]);
		if (!dispatch(h, e) || !h.isConnected || !h.contains(SELECTION.getRangeAt(0).commonAncestorContainer))
			return true;
	}
	// where lines are kept as they are, those of text are its own
	const at = active().startContainer, lines = plain && tell && /\n/.test(text ?? '') && keepslines(istext(at) ? at : {parentNode: at});
	keepundo(h, () => {
		if (!lines)
			return act(plain ? 'inserttext' : 'inserthtml', plain ? text ?? '' : html);
		whole = true;
		try {
			act('inserttext', text.replace(/\n$/, ''));
		} finally {
			whole = false;
		}
		if (/\n$/.test(text))
			act('insertlinebreak', '');
	});
	store.mode = 'ro';	// (what was pasted, for who is told of it: Input Events 4.1.2)
	told(h, 'insertFromPaste', only || plain && !tell ? text : null, only || plain && !tell ? null : new DataTransfer(KEY, store));
	store.mode = 'gone';
	return true;
}
function saycolour(v) {
	const c = colourof(v);
	return !c ? lowascii(v) : c[3] === 255 ? `rgb(${c.slice(0, 3).join(', ')})` : `rgba(${c.slice(0, 3).join(', ')}, ${+(c[3] / 255).toFixed(3)})`;
}
return {exec, act, cut, paste, enabled, supported, state, indeterm, value};
}
