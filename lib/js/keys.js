// keys.js - what a key does in a page: types and edits (a text field, a
// textarea, contenteditable), moves the caret and the focus, works the
// control that has it, scrolls (UI Events 5, Input Events 2, HTML 6.6-6.8).
// Put into dom.js where a line says so.

const KEYNAMED = {0xe000: 'Unidentified', 0xe001: 'Cancel', 0xe002: 'Help', 0xe003: 'Backspace', 0xe004: 'Tab', 0xe005: 'Clear',
	0xe006: 'Enter', 0xe007: 'Enter', 0xe008: 'Shift', 0xe009: 'Control', 0xe00a: 'Alt', 0xe00b: 'Pause', 0xe00c: 'Escape', 0xe00d: ' ',
	0xe00e: 'PageUp', 0xe00f: 'PageDown', 0xe010: 'End', 0xe011: 'Home', 0xe012: 'ArrowLeft', 0xe013: 'ArrowUp', 0xe014: 'ArrowRight',
	0xe015: 'ArrowDown', 0xe016: 'Insert', 0xe017: 'Delete', 0xe03d: 'Meta', 0xe050: 'Shift', 0xe051: 'Control', 0xe052: 'Alt', 0xe053: 'Meta'};
for (let k = 1; k <= 12; k++)
	KEYNAMED[0xe030 + k] = 'F' + k;
for (let k = 0; k < 10; k++)
	KEYNAMED[0xe01a + k] = String(k);
const KEYCODES = {Backspace: 8, Tab: 9, Enter: 13, Shift: 16, Control: 17, Alt: 18, Pause: 19, Escape: 27, ' ': 32, PageUp: 33, PageDown: 34,
	End: 35, Home: 36, ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40, Insert: 45, Delete: 46, Meta: 91,
	';': 186, ':': 186, '=': 187, '+': 187, ',': 188, '<': 188, '-': 189, '_': 189, '.': 190, '>': 190, '/': 191, '?': 191, '`': 192, '~': 192,
	'[': 219, '{': 219, '\\': 220, '|': 220, ']': 221, '}': 221, "'": 222, '"': 222,
	')': 48, '!': 49, '@': 50, '#': 51, '$': 52, '%': 53, '^': 54, '&': 55, '*': 56, '(': 57};
const PUNCTCODES = {186: 'Semicolon', 187: 'Equal', 188: 'Comma', 189: 'Minus', 190: 'Period', 191: 'Slash', 192: 'Backquote',
	219: 'BracketLeft', 220: 'Backslash', 221: 'BracketRight', 222: 'Quote'};
function keyinit(name, how) {
	let kc = KEYCODES[name], code = name;
	if (kc === undefined)
		kc = /^F\d/.test(name) ? 111 + +name.slice(1) : /^[a-z0-9]$/i.test(name) ? upper(name).charCodeAt(0) : 0;
	if (name === ' ')
		code = 'Space';
	else if (/^[a-z]$/i.test(name))
		code = 'Key' + upper(name);
	else if (name.length === 1)
		code = PUNCTCODES[kc] || (kc >= 48 && kc <= 57 ? 'Digit' + (kc - 48) : '');
	else if (['Shift', 'Control', 'Alt', 'Meta'].includes(name))
		code = name + 'Left';
	return {bubbles: true, cancelable: true, composed: true, view: G, key: name, code, keyCode: kc, which: kc,
		shiftKey: !!(how & 1), ctrlKey: !!(how & 2), altKey: !!(how & 4), metaKey: !!(how & 8)};
}

// key k (a character, a rune of the keyboard's, or WebDriver's number) at
// what has the focus; how: 1 shift, 2 control, 4 alt, 8 meta held; 16 it
// only goes down, 32 only comes up.  True if the page or this took it.
let held = 0;	// which of shift and the like are down
let spacedown = 0;	// what a space bar held down is to click
function keyed(node, k, how) {
	const name = KEYNAMED[k] || KEYNAMES[k] || String.fromCodePoint(k);
	if (name === 'Escape' && !(how & 32) && fullscreenel()) {	// the person's way out: the page is not asked
		leavefullscreen();
		return true;
	}
	const at = () => {
		let i = element(node) || (focused && indocument(focused) ? focused : 0);
		const r = i && FRAMERECS.get(i);
		if (r && r.doc)	// (a frame that has the focus: its page has the keys)
			i = idof(r.doc.body || r.doc.documentElement);
		return i || idof(document.body || document.documentElement);
	};
	const init = keyinit(name, how);
	const m = {Shift: 1, Control: 2, Alt: 4, Meta: 8}[name];
	held = how & 32 && m ? how & 15 & ~m : how & 15;
	let took = false;
	bypointer = 0;
	if (focused && N.attr(focused, NORING) !== null)
		N.delattr(focused, NORING);
	if (!(how & 32)) {
		clickedat = 0;	// (a key between two clicks: neither is the other's second)
		const i = at();
		took = !fire(wrap(i), 'keydown', init, KeyboardEvent);
		if (!took) {
			const chars = (name.length === 1 || [...name].length === 1) && !(how & (2 | 8));
			const j = at();
			if (chars || name === 'Enter')
				took = !fire(wrap(j), 'keypress', Object.assign({}, init, name === 'Enter' ? {keyCode: 13, which: 13, charCode: 13} :
					{charCode: name.codePointAt(0), keyCode: name.codePointAt(0), which: name.codePointAt(0)}), KeyboardEvent);
			if (!took || N.name(j) === 'option' && inpicker(j))
				try { took = markkey(name) || keydefault(at(), name, how, chars); } catch (x) { report(x); }
		} else
			spacedown = 0;
	}
	if (!(how & 16)) {
		const i = at();
		if (!fire(wrap(i), 'keyup', init, KeyboardEvent))
			took = true;
		else if (name === ' ' && spacedown === i) {
			wrap(i).click();
			took = true;
		}
		if (name === ' ')
			spacedown = 0, markactive(0);
	}
	return took;
}

const TEXTENTRY = new Set(['text', 'search', 'url', 'tel', 'password', 'email', 'number', 'date', 'time', 'month', 'week', 'datetime-local']);
const istextarea = (i) => N.name(i) === 'textarea' && N.ns(i) === 0;
const istextfield = (i) => istextarea(i) || N.name(i) === 'input' && N.ns(i) === 0 && TEXTENTRY.has(lowertype(i));
const canedit = (i) => N.attr(i, 'readonly') === null && !isdisabled(i);

// the outermost element of the editable part i is in, 0 for none
// where the caret goes in an editing host given the focus: its first
// place, or the start of the block whose first content is no text of the
// host's (a control, a rule, something not to be edited)
function firstplace(h) {
	let block = h;
	for (let n = N.first(h); n;) {
		const k = N.kind(n);
		if (k === TEXT && /[^ \t\n\r\f]/.test(N.data(n)) || k === ELEMENT && N.name(n) === 'br')
			break;
		let down = 0;
		if (k === ELEMENT) {
			if ((N.attr(n, 'contenteditable') || '').toLowerCase() === 'false' || ['input', 'textarea', 'select', 'button', 'hr', 'img', 'video', 'canvas', 'iframe', 'object'].includes(N.name(n)))
				return [wrap(block), 0];
			down = N.first(n);
			if (down && !/^(inline|contents|none)$/.test(N.computed(n, 'display')))
				block = n;
		}
		for (n = down || n; n && !down; n = N.parent(n)) {
			if (n === h || N.next(n))
				break;
			if (n === block)
				block = N.parent(n);
		}
		if (!down)
			n = n === h ? 0 : N.next(n);
	}
	const l = places(h);
	return l.length ? [wrap(l[0][0]), l[0][1]] : [wrap(h), 0];
}
function edithost(i) {
	let h = 0;
	for (let p = i; p; p = N.parent(p)) {
		if (N.kind(p) !== ELEMENT)
			continue;
		const v = (N.attr(p, 'contenteditable') ?? 'inherit').toLowerCase();
		if (v === '' || v === 'true' || v === 'plaintext-only')
			h = p;
		else if (v === 'false')
			return h;
		if (DESIGNMODE && N.kind(N.parent(p)) === DOCUMENT && W[N.parent(p)] && W[N.parent(p)]._design)
			h = p;
	}
	return h;
}

// ---- a select's list that the page styles (appearance: base-select): its options have the focus ----

// (one that is a list box has no picker to ask of)
const isbased = (s) => N.computed(s, 'appearance') === 'base-select' && (!dropsdown(s) || N.computed(s, '::picker(select) appearance') === 'base-select');
const dropsdown = (s) => !(parseInt(N.attr(s, 'size') || (N.attr(s, 'multiple') !== null ? '4' : '1')) > 1);
const optionworks = (o) => N.attr(o, 'disabled') === null && !groupoff(o) && shownopt(o);
function selectround(i) {	// the select i is or is in, 0 for none
	for (let p = i; p && N.kind(p) === ELEMENT; p = N.parent(p))
		if (N.name(p) === 'select' && N.ns(p) === 0)
			return p;
	return 0;
}
// the select in whose list, open or a list box, i is
function inpicker(i) {
	const s = selectround(N.parent(i));
	return s && (N.attr(s, '\u0000select-open') !== null || !dropsdown(s)) && !isdisabled(s) && isbased(s) && !pickbutton(i) ? s : 0;
}
// the button a select shows, its first child: what it does is the select's
const pickbutton = (i) => N.name(i) === 'button' && N.ns(i) === 0 && N.name(N.parent(i)) === 'select' && N.ns(N.parent(i)) === 0 && N.children(N.parent(i), true)[0] === i;
// what but its options takes the focus in a select's list
function pickerholds(s) {
	return N.descendants(s, 'name', '*').filter((c) => N.name(c) !== 'option' && canfocus(c) && shownbox(c));
}
// whether option o is where Tab stops in its list
function optionstop(o) {
	const s = inpicker(o);
	if (!s)
		return false;
	if (dropsdown(s))
		return pickerholds(s).length > 0;
	const os = optsin(s).filter(optionworks);
	return (os.includes(focused) ? focused : os.find((x) => wrap(x).selected) || os[0]) === o;
}
// its room, [top, bottom] on the page
function pickerview(s) {
	if (!dropsdown(s)) {
		const b = N.box(s), top = b[2] + (parseFloat(N.computed(s, 'border-top-width')) || 0);
		return [top, top + wrap(s).clientHeight];
	}
	const v = N.computed(s, '\u0000picker').split(' ').map(Number);
	return v.length === 4 ? [v[1], v[1] + v[3]] : [0, 0];
}
// the focus on option o, its list scrolled no further than shows it
function optionfocus(o, s) {
	wrap(o).focus({preventScroll: true});
	if (!connected(o))
		return;
	if (!dropsdown(s))
		return scrollinto(o, {block: 'nearest', inline: 'nearest'});
	const [a, b] = pickerview(s), r = N.box(o), by = r[2] < a ? r[2] - a : r[2] + r[4] > b ? r[2] + r[4] - b : 0;
	if (by && b > a)
		N.computed(s, '\u0000picker 0 ' + by);
}
function pickergone(n) {	// taken out of the document
	if (N.kind(n) === ELEMENT)
		for (const s of [n, ...N.descendants(n, 'name', 'select')])
			if (N.name(s) === 'select' && N.attr(s, '\u0000select-open') !== null)
				N.delattr(s, '\u0000select-open');
}
function pickerset(s) {	// its size or multiple changed: a list box has no list to open
	if (N.name(s) === 'select' && N.attr(s, '\u0000select-open') !== null && !dropsdown(s))
		dropdown(wrap(s), false);
}
function pickerfocus(s) {	// it has been opened
	if (N.attr(s, '\u0000select-open') === null || !dropsdown(s) || !isbased(s))
		return;
	const held = pickerholds(s);
	const os = optsin(s), k = wrap(s).selectedIndex, o = k >= 0 && optionworks(os[k]) ? os[k] : os.find(optionworks);
	if (held.length && (!os.length || wrap(held[0]).compareDocumentPosition(wrap(os[0])) & 4))
		wrap(held[0]).focus();
	else if (o)
		optionfocus(o, s);
}
function pickersout(but) {	// closed by what comes over them, unless it is in one
	for (const o of document.querySelectorAll('select:open'))
		if (!o.contains(wrap(but)))
			dropdown(o, false);
}
function optionpicked(o, s) {
	const el = wrap(s), k = optsin(s).indexOf(o);
	if (el.multiple) {
		wrap(o).selected = !wrap(o).selected;
		userchanged(s);
		return;
	}
	const other = k !== el.selectedIndex;
	if (dropsdown(s))
		dropdown(el, false);
	if (other) {
		el.selectedIndex = k;
		userchanged(s);
	} else
		wrap(o).selected = true;	// (chosen by hand now, whatever its attribute says)
}
let pickerpressed = 0;	// the select the button went down on, that did or was kept from doing what that does
function pickerpress(i, may) {
	const s = selectround(i);
	pickerpressed = 0;
	if (!s || !dropsdown(s) || isdisabled(s) || !isbased(s) || N.name(i) === 'option' && N.attr(s, '\u0000select-open') !== null)
		return;
	if (!may)
		pickerpressed = s;
	else if (N.attr(s, '\u0000select-open') === null) {
		pickerpressed = s;
		const was = pointerfocus;
		pointerfocus = true;	// (the option that has the focus of it leaves what is pressed :active)
		try { dropdown(wrap(s), true); } finally { pointerfocus = was; }
	}
}
// what a click does to a list and an option of it; true if it did
function pickerclicked(i, forwarded) {
	let o = i;
	while (o && N.kind(o) === ELEMENT && N.name(o) !== 'option' && N.name(o) !== 'select')
		o = N.parent(o);
	if (o && N.name(o) === 'option') {
		const s = inpicker(o);
		if (!s)
			return false;
		if (optionworks(o))
			optionpicked(o, s);
		return true;
	}
	const s = selectround(i);
	if (!s || !dropsdown(s))
		return false;
	if (i !== s && !pickbutton(i) && !pickbutton(wrap(i).closest('select > button') ? idof(wrap(i).closest('select > button')) : i) && inpicker(i))
		return false;	// (in its list)
	if (i === s && N.attr(s, '\u0000select-open') !== null) {
		const b = N.box(s);
		if (lastat && (lastat[1] < b[2] || lastat[1] > b[2] + b[4] || lastat[0] < b[1] || lastat[0] > b[1] + b[3]))
			return false;	// (on the list, between what it holds)
	}
	const was = pickerpressed;
	pickerpressed = 0;
	if (was === s)
		return true;
	if (N.attr(s, '\u0000select-open') === null) {
		if (!forwarded || i !== s || isdisabled(s))
			return false;
		dropdown(wrap(s), true);	// (its label was clicked)
		return true;
	}
	dropdown(wrap(s), false);
	return true;
}
function pickerkey(o, s, name, shift, chars) {
	const os = optsin(s).filter(optionworks), at = os.indexOf(o), mode = N.computed(s, 'writing-mode');
	const go = (k) => {
		if (os.length)
			optionfocus(os[Math.max(0, Math.min(os.length - 1, k))], s);
		return true;
	};
	const drops = dropsdown(s);
	if (chars && name !== ' ' || name === ' ' && typeahead && N.now() - typedat < 1000) {
		const k = typedto(os, at, name);
		return k < 0 || go(k);
	}
	switch (name) {
	case 'Escape':
		if (drops)
			dropdown(wrap(s), false);
		return drops;
	case 'Tab':
		if (drops && !pickerholds(s).length)
			dropdown(wrap(s), false);
		return tabto(shift);
	case 'ArrowDown':	return go(at + 1);
	case 'ArrowUp':	return go(at - 1);
	case 'ArrowLeft': case 'ArrowRight': {
		if (mode === 'horizontal-tb')
			return true;
		return go(at + (name === 'ArrowRight' === /-lr$/.test(mode) ? 1 : -1));
	}
	case 'Home':	return go(0);
	case 'End':	return go(os.length - 1);
	case 'PageUp': case 'PageDown': {
		// the last in view, or the first; from there a page further
		const [a, b] = pickerview(s), by = name === 'PageUp' ? -1 : 1, seen = (k) => { const r = N.box(os[k]); return r[2] >= a - 1 && r[2] + r[4] <= b + 1; };
		let k = Math.max(at, 0);
		while (k + by >= 0 && k + by < os.length && seen(k + by))
			k += by;
		if (k === at)
			k = at + by * Math.max(1, Math.floor((b - a) / (N.box(os[k])[4] || 24)) - 1);
		return go(k);
	}
	case ' ': case 'Enter':
		if (o && !drops && !wrap(s).multiple && wrap(o).selected) {	// (a list box's can be left with none)
			wrap(s).selectedIndex = -1;
			userchanged(s);
		} else if (o)
			optionpicked(o, s);
		return true;
	}
	return false;
}

function keydefault(i, name, how, chars) {
	const shift = !!(how & 1), ctrl = !!(how & (2 | 8)), alt = !!(how & 4), nm = N.name(i);
	if (nm === 'option' && !ctrl && !alt) {
		const s = inpicker(i);
		if (s)
			return pickerkey(i, s, name, shift, chars);
	} else if (nm !== 'select' && !ctrl && !alt && /^(Escape|ArrowUp|ArrowDown)$/.test(name) && !(istextfield(i) && name !== 'Escape')) {	// something else in a list
		const s = inpicker(i);
		if (s && dropsdown(s)) {
			const os = optsin(s).filter(optionworks), o = wrap(i).closest('option');
			return pickerkey(o ? idof(o) : os.findLast((x) => wrap(x).compareDocumentPosition(wrap(i)) & 4) || 0, s, name, shift, false);
		}
	}
	if (name === 'Escape') {
		if (nm === 'select' && N.attr(i, '\u0000select-open') !== null) {
			dropdown(wrap(i), false);
			return true;
		}
		const had = interestescape();
		return escaped() || had;
	}
	if (name === 'Tab' && !ctrl && !alt)
		return tabto(shift);
	if (!ctrl && !alt && !shift && fgkey(i, name))
		return true;
	if (ctrl && (!alt || shift) && /^[cxv]$/i.test(name) && (!shift || lower(name) === 'v')) {	// (what the page itself has copied: clipcommand)
		const host = SELECTION && SELECTION.focusNode ? edithost(idof(SELECTION.focusNode)) : 0;
		clipcommand({c: 'copy', x: 'cut', v: 'paste'}[lower(name)], istextfield(i) ? i : 0, host ? wrap(host) : null, shift);	// (Ctrl+Shift+V: its text alone)
		return true;
	}
	if (istextfield(i)) {
		if (fieldkey(i, name, shift, ctrl, alt, chars))
			return true;
	} else if (N.ns(i) === 0 && !isdisabled(i) && controlkey(i, name, shift, ctrl, chars))
		return true;
	const sn = SELECTION && SELECTION.focusNode, host = sn ? edithost(idof(sn)) : 0;
	if (!istextfield(i) && (host || edithost(i))) {
		if (richkey(host || edithost(i), name, shift, ctrl, alt, chars))
			return true;
	} else if (!istextfield(i) && shift && sn && /^Arrow|^Home$|^End$/.test(name) && !SELECTION.isCollapsed)
		return movecaret(name, true, ctrl);
	if (name === 'Enter' && !ctrl && (nm === 'a' && N.attr(i, 'href') !== null)) {
		wrap(i).click();
		return true;
	}
	return scrollkey(i, name, shift, ctrl);
}

// ---- controls ----

function controlkey(i, name, shift, ctrl, chars) {
	const nm = N.name(i), el = wrap(i), t = nm === 'input' ? lowertype(i) : nm;
	if (nm === 'button' || nm === 'summary' || nm === 'input' && !['range', 'color', 'hidden'].includes(t)) {
		const box = t === 'checkbox' || t === 'radio';
		if (name === ' ') {
			if (nm === 'summary') {
				el.click();
				return true;
			}
			spacedown = i, markactive(i);
			return true;
		}
		if (name === 'Enter' && !box) {
			el.click();
			return true;
		}
		if (name === 'Enter' && box)
			return sendimplicit(i);
		if (t === 'radio' && /^Arrow/.test(name)) {
			const by = name === 'ArrowDown' || name === 'ArrowRight' ? 1 : -1;
			const g = select(treeroot(i), 'input[type=radio]', true).filter((r) => (N.attr(r, 'name') || '') !== '' && N.attr(r, 'name') === N.attr(i, 'name') &&
				formowner(r) === formowner(i) && (r === i || !isdisabled(r) && shownbox(r) && !inertat(r)));
			if (g.length > 1) {
				const r = g[(g.indexOf(i) + by + g.length) % g.length];
				wrap(r).focus();
				wrap(r).click();
			}
			return true;
		}
	}
	if (t === 'range') {
		const lo = limitof(i, t, 'min'), hi = Math.max(lo, limitof(i, t, 'max')), st = stepof(i, t) || (hi - lo) / 100, v = +el.value;
		const back = N.computed(i, 'direction') === 'rtl' ? -1 : 1;
		const to = {ArrowRight: v + st * back, ArrowUp: v + st, ArrowLeft: v - st * back, ArrowDown: v - st, Home: lo, End: hi,
			PageUp: v + Math.max(st, (hi - lo) / 10), PageDown: v - Math.max(st, (hi - lo) / 10)}[name];
		if (to === undefined)
			return false;
		el.value = String(Math.min(hi, Math.max(lo, to)));
		if (+el.value !== v)
			userchanged(i);
		return true;
	}
	if (nm === 'select')
		return selectkey(i, el, name, chars);
	return false;
}
function userchanged(i) {
	usered(i);
	fire(wrap(i), 'input', {bubbles: true, composed: true}, Event);
	fire(wrap(i), 'change', {bubbles: true});
}
let typeahead = '', typedat = 0;
// the option what is typed leads to from the one at cur, -1 for none
let typedin = 0;	// (the select it was typed to)
function typedto(os, cur, name) {
	const s = os.length ? selectround(os[0]) : 0;
	if (N.now() - typedat > 1000 || s !== typedin)
		typeahead = '';
	typedat = N.now();
	typedin = s;
	typeahead += name.toLowerCase();
	const same = /^(.)\1*$/u.test(typeahead), want = same ? typeahead[0] : typeahead;
	for (let d = same ? 1 : 0; d <= os.length && os.length; d++) {
		const k = (Math.max(cur, 0) + d) % os.length;
		if (optionworks(os[k]) && wrap(os[k]).label.trim().toLowerCase().startsWith(want))
			return k;
	}
	return -1;
}
function selectkey(i, el, name, chars) {
	const os = optsin(i), open = N.attr(i, '\u0000select-open') !== null;
	if (dropsdown(i) && isbased(i)) {
		if (open)
			return pickerkey(os[el.selectedIndex] || 0, i, name, false, chars);
		if (/^( |Enter|Arrow.*)$/.test(name) && !(name === ' ' && typeahead && N.now() - typedat < 1000)) {
			dropdown(el, true);
			return true;
		}
	}
	const go = (k, by) => {
		while (k >= 0 && k < os.length && !optionworks(os[k]))
			k += by;
		if (k < 0 || k >= os.length || k === el.selectedIndex)
			return true;
		el.selectedIndex = k;
		userchanged(i);
		return true;
	};
	const cur = el.selectedIndex;
	if (chars && name !== ' ' || name === ' ' && typeahead && N.now() - typedat < 1000) {
		const k = typedto(os, cur, name);
		return k < 0 || go(k, 1);
	}
	switch (name) {
	case 'ArrowDown': case 'ArrowRight':	return go(cur + 1, 1);
	case 'ArrowUp': case 'ArrowLeft':	return go(cur < 0 ? os.length - 1 : cur - 1, -1);
	case 'Home': case 'PageUp':	return go(0, 1);
	case 'End': case 'PageDown':	return go(os.length - 1, -1);
	case ' ': case 'Enter':
		if (name === 'Enter' && !open)
			return sendimplicit(i) || true;
		if (dropsdown(i))
			dropdown(el, !open);
		return true;
	}
	return false;
}
const shownopt = (o) => N.computed(o, 'display') !== 'none';

// Enter in a field: its form sent by the button it would be by hand (HTML 4.10.21.2)
function sendimplicit(i) {
	const f = formowner(i);
	if (!f)
		return false;
	const b = formcontrols(f, 'button,input').find((c) => N.name(c) === 'button' ? buttontype(c) === 'submit' : /^(submit|image)$/.test(lowertype(c)));
	if (b) {
		if (!isdisabled(b))
			wrap(b).click();
		return true;
	}
	if (formcontrols(f, 'input').filter((c) => TEXTENTRY.has(lowertype(c))).length > 1)
		return true;
	wrap(f).requestSubmit();
	return true;
}

// ---- a text field ----

const TYPED = new Map();	// fields typed into since they were given the focus or last told a change -> what was there before
function committed(i) {	// (before it loses the focus, or its form is sent)
	const was = TYPED.get(i);
	if (!TYPED.delete(i))
		return;
	usered(i);
	if (was === rawvalue(i))	// (typed back)
		return;
	fire(wrap(i), 'change', {bubbles: true});
}
const segs = typeof Intl === 'object' && Intl.Segmenter ? new Intl.Segmenter(undefined, {granularity: 'grapheme'}) : null;
function nextch(s, k) {
	if (k >= s.length)
		return k;
	const c = s.codePointAt(k);
	if (c < 0x300 && !(s.charCodeAt(k + 1) >= 0x300) && !(c === 13 && s[k + 1] === '\n'))
		return k + 1;
	for (const g of segs ? segs.segment(s.slice(k, k + 64)) : [{segment: String.fromCodePoint(c)}])
		return k + g.segment.length;
	return k + 1;
}
function prevch(s, k) {
	if (k <= 0)
		return 0;
	let b = Math.max(0, k - 32);
	if (b && s.charCodeAt(b) >= 0xdc00 && s.charCodeAt(b) < 0xe000)
		b--;
	for (let n = b; n < k; n = nextch(s, n))
		b = n;
	return b;
}
const WORDCH = /[\p{L}\p{N}\p{M}_]/u;
const EASTWORD = /[\p{Script=Hangul}\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/u;
function nextword(s, k) {
	while (k < s.length && !WORDCH.test(s[k]))
		k++;
	for (const ea = k < s.length && EASTWORD.test(s[k]); k < s.length && WORDCH.test(s[k]) && EASTWORD.test(s[k]) === ea; k++)
		;
	return k;
}
function prevword(s, k) {
	while (k > 0 && !WORDCH.test(s[k - 1]))
		k--;
	for (const ea = k > 0 && EASTWORD.test(s[k - 1]); k > 0 && WORDCH.test(s[k - 1]) && EASTWORD.test(s[k - 1]) === ea; k--)
		;
	return k;
}
// what i holds as typed (a number's half-typed text too), and the caret in it
const rawvalue = (i) => istextarea(i) ? wrap(i).value : N.attr(i, 'value') || '';
function fieldsel(i) {
	const n = rawvalue(i).length, v = ctlsel.get(i) || [n, n, 'none'];
	return [Math.min(v[0], n), Math.min(v[1], n), v[2]];
}
function putsel(i, a, f) {	// from the anchor to the focus
	const was = fieldsel(i), s = Math.min(a, f), e = Math.max(a, f);
	ctlsel.set(i, [s, e, a < f ? 'forward' : a > f ? 'backward' : 'none']);
	if (was[0] !== s || was[1] !== e)
		settimer(() => fire(wrap(i), 'select', {bubbles: true}), 0, [], false), seltold(i);
	showctlsel();
}
function putraw(i, v) {	// what is typed, not set by a script
	const was = rawvalue(i);
	putting = true;
	if (istextarea(i))
		wrap(i).value = v;
	else
		setstate(i, 'value', v);
	putting = false;
	if (!TYPED.has(i))
		TYPED.set(i, was);
	edited(i);
}
const HASLENGTH = new Set(['text', 'search', 'url', 'tel', 'email', 'password']);	// (maxlength applies to)
function fieldedit(i, type, data, s, e, quiet) {	// (quiet: a command's, which no beforeinput tells of)
	if (!canedit(i) || !renders(i))	// (one that is hidden takes nothing, though it has the focus still)
		return true;
	const el = wrap(i), v = rawvalue(i);
	let put = data === null || type.startsWith('delete') ? '' : data;
	if (type === 'insertLineBreak')
		put = '\n';
	const max = N.attr(i, 'maxlength') !== null && (istextarea(i) || HASLENGTH.has(lowertype(i))) ? parseInt(N.attr(i, 'maxlength')) : -1;
	if (max >= 0 && put && v.length - (e - s) + put.length > max)	// (and no half of a character)
		put = put.slice(0, Math.max(0, max - (v.length - (e - s)))).replace(/[\ud800-\udbff]$/, '');
	const ev = {bubbles: true, composed: true, inputType: type, data: type === 'insertLineBreak' ? null : type.startsWith('delete') ? null : data};
	if (put && !istextarea(i) && lowertype(i) === 'number' && !/^-?\d*\.?\d*([eE][-+]?\d*)?$/.test(v.slice(0, s) + put + v.slice(e)))
		return true;	// (no number is written so)
	if (!quiet && !fire(el, 'beforeinput', Object.assign({cancelable: true}, ev), InputEvent))
		return true;
	if (put === '' && s === e || rawvalue(i) !== v || !quiet && !renders(i))
		return true;
	putraw(i, v.slice(0, s) + put + v.slice(e));
	VALUERANGES.size && valueedited(i, v, s, e - s, put.length);
	ctlsel.set(i, [s + put.length, s + put.length, 'none']);
	fire(el, 'input', ev, InputEvent);
	showctlsel();
	return true;
}
function fieldkey(i, name, shift, ctrl, alt, chars) {
	const [s, e, d] = fieldsel(i), v = rawvalue(i), area = istextarea(i), t = area ? '' : lowertype(i);
	const f = d === 'backward' ? s : e, a = d === 'backward' ? e : s;
	const go = (k, over) => { putsel(i, shift ? a : k, k); return true; };
	if (DATETYPES.has(t) && datekey(i, t, name, chars))
		return true;
	switch (name) {
	case 'Enter':
		if (area)
			return fieldedit(i, 'insertLineBreak', null, s, e);
		committed(i);
		return sendimplicit(i) || true;
	case 'Backspace':
		return s !== e ? fieldedit(i, 'deleteContentBackward', null, s, e) :
			fieldedit(i, ctrl ? 'deleteWordBackward' : 'deleteContentBackward', null, ctrl ? prevword(v, s) : prevch(v, s), s);
	case 'Delete':
		return s !== e ? fieldedit(i, 'deleteContentForward', null, s, e) :
			fieldedit(i, ctrl ? 'deleteWordForward' : 'deleteContentForward', null, s, ctrl ? nextword(v, s) : nextch(v, s));
	case 'ArrowLeft': case 'ArrowRight': {
		const on = (name === 'ArrowRight') !== (N.computed(i, 'direction') === 'rtl');
		if (s !== e && !shift && !ctrl)
			return go(on ? e : s);
		return go(ctrl ? on ? nextword(v, f) : prevword(v, f) : on ? nextch(v, f) : prevch(v, f));
	}
	case 'Home':
		return go(area && !ctrl ? v.lastIndexOf('\n', f - 1) + 1 : 0);
	case 'End': {
		const k = area && !ctrl ? v.indexOf('\n', f) : -1;
		return go(k < 0 ? v.length : k);
	}
	case 'ArrowUp': case 'ArrowDown': {
		const up = name === 'ArrowUp';
		if (t === 'number' && canedit(i)) {
			const was = wrap(i).value;
			try { up ? wrap(i).stepUp() : wrap(i).stepDown(); } catch (x) {}
			if (wrap(i).value !== was)
				userchanged(i);
			return true;
		}
		if (!area)
			return go(up ? 0 : v.length);
		const b = v.lastIndexOf('\n', f - 1) + 1, col = f - b;
		if (up) {
			if (!b)
				return go(0);
			const pb = v.lastIndexOf('\n', b - 2) + 1;
			return go(Math.min(pb + col, b - 1));
		}
		const nb = v.indexOf('\n', f) + 1;
		if (!nb)
			return go(v.length);
		const ne = v.indexOf('\n', nb);
		return go(Math.min(nb + col, ne < 0 ? v.length : ne));
	}
	}
	if (ctrl && lower(name) === 'a') {
		putsel(i, 0, v.length);
		return true;
	}
	if (chars && !(t === 'number' && !/[0-9eE.+-]/.test(name)))
		return fieldedit(i, 'insertText', name, s, e);
	return chars;
}

// a date or a time typed a part at a time, as the control shows its parts
const DATEPARTS = {date: ['M', 'D', 'Y'], time: ['h', 'm', 'a'], month: ['O', 'Y'], week: ['W', 'Y'], 'datetime-local': ['M', 'D', 'Y', 'h', 'm', 'a']};
const DATING = new Map();	// a control's parts so far, and which is next
function datekey(i, t, name, chars) {
	const parts = DATEPARTS[t];
	let st = DATING.get(i);
	if (!st || st.value !== wrap(i).value) {
		st = {at: 0, typed: '', p: {}, value: wrap(i).value};
		const m = /^(?:(\d+)-(?:W(\d+)|(\d+)(?:-(\d+))?))?T?(?:(\d+):(\d+))?/.exec(st.value);
		if (st.value && m) {
			const h = +m[5];
			st.p = {Y: +m[1], W: +m[2], M: +m[3], O: +m[3], D: +m[4], h: h % 12 || 12, m: +m[6], a: h >= 12 ? 1 : 0};
		}
		DATING.set(i, st);
	}
	const put = () => {
		const p = st.p, two = (n) => String(n).padStart(2, '0');
		let v = '';
		if (parts.every((x) => p[x] !== undefined && p[x] === p[x])) {
			const h = two(p.h % 12 + (p.a ? 12 : 0)) + ':' + two(p.m), y = String(p.Y).padStart(4, '0');
			v = {date: y + '-' + two(p.M) + '-' + two(p.D), time: h, month: y + '-' + two(p.O), week: y + '-W' + two(p.W),
				'datetime-local': y + '-' + two(p.M) + '-' + two(p.D) + 'T' + h}[t];
		}
		const el = wrap(i), was = el.value;
		if (v !== was || !v)
			el.value = v;
		st.value = el.value;
		if (st.value !== was) {
			TYPED.delete(i);
			userchanged(i);
		}
	};
	if (!canedit(i))
		return name !== 'Tab';
	const x = parts[st.at];
	if (/^[0-9]$/.test(name) && x !== 'a') {
		st.typed += name;
		const n = +st.typed, max = {M: 12, O: 12, D: 31, Y: 9999, h: 12, m: 59, W: 53}[x];
		st.p[x] = n;
		if (n * 10 > max || st.typed.length >= String(max).length) {
			st.typed = '';
			if (st.at < parts.length - 1)
				st.at++;
		}
		put();
		return true;
	}
	if (x === 'a' && /^[ap]$/i.test(name)) {
		st.p.a = /p/i.test(name) ? 1 : 0;
		put();
		return true;
	}
	switch (name) {
	case 'ArrowLeft': case 'ArrowRight':
		st.typed = '';
		st.at = Math.min(parts.length - 1, Math.max(0, st.at + (name === 'ArrowRight' ? 1 : -1)));
		return true;
	case 'Backspace': case 'Delete':
		st.typed = '';
		delete st.p[x];
		put();
		return true;
	case 'ArrowUp': case 'ArrowDown': {
		const [lo, hi] = {M: [1, 12], O: [1, 12], D: [1, 31], Y: [1, 9999], h: [1, 12], m: [0, 59], W: [1, 53], a: [0, 1]}[x];
		const n = st.p[x], by = name === 'ArrowUp' ? 1 : -1;
		st.p[x] = n === undefined || n !== n ? x === 'Y' ? new Date().getFullYear() : by > 0 ? lo : hi : n + by > hi ? lo : n + by < lo ? hi : n + by;
		put();
		return true;
	}
	}
	return chars;
}
// Tab from part to part of such a control; false once past its ends
function datetab(i, back) {
	const parts = N.name(i) === 'input' && N.ns(i) === 0 ? DATEPARTS[lowertype(i)] : undefined;
	if (!parts)
		return false;
	const st = DATING.get(i) || {at: 0, typed: '', p: {}, value: wrap(i).value};
	const k = st.at + (back ? -1 : 1);
	if (k < 0 || k >= parts.length) {
		st.at = back ? parts.length - 1 : 0;
		st.typed = '';
		return false;
	}
	st.at = k;
	st.typed = '';
	DATING.set(i, st);
	return true;
}

// ---- the caret in the page's text ----

const blockish = (i) => !/^(inline|contents|ruby|ruby-text)$/.test(N.computed(i, 'display') || 'inline');
function blockof(n) {
	let p = N.kind(n) === ELEMENT ? n : N.parent(n);
	while (p && N.kind(p) === ELEMENT && !blockish(p))
		p = N.parent(p);
	return p;
}
// the text of the page a caret goes through, in order
function textlist(top) {
	const l = [], go = (i) => {
		for (const c of N.children(i, false)) {
			const k = N.kind(c);
			if (k === TEXT) {
				if (N.data(c).length)
					l.push(c);
			} else if (k === ELEMENT) {
				const nm = N.name(c);
				if (nm === 'script' || nm === 'style' || nm === 'template' || nm === 'head' || N.computed(c, 'display') === 'none' || istextfield(c) || nm === 'select' || nm === 'button')
					continue;
				if ((N.attr(c, 'contenteditable') || '').toLowerCase() === 'false' && edithost(i))
					l.push(-c);	// passed as one
				else if (nm === 'br' || nm === 'img')
					l.push(-c);
				else
					go(c);
			}
		}
	};
	go(top);
	return l;
}
const keepsspace = (n) => /^(pre|break-spaces)/.test(N.computed(N.parent(n), 'white-space') || '');
const visible = (n) => N.computed(N.parent(n), 'visibility') !== 'hidden' && N.computed(N.parent(n), 'user-select') !== 'none';
// the caret's places in top, as [node, offset, block], each once: a
// blank that shows none has none
function places(top) {
	const r = [];
	let last = 0, blank = true;
	for (const n of textlist(top)) {
		if (n < 0) {
			const c = -n, p = N.parent(c), k = N.children(p, false).indexOf(c), b = blockof(p);
			if (last !== b)
				r.push([p, k, b, ' ']);
			if (N.name(c) === 'br') {
				last = 0;
				blank = true;
			} else {
				r.push([p, k + 1, b, '\ufffc']);
				last = b;
				blank = false;
			}
			continue;
		}
		if (!visible(n))
			continue;
		const s = N.data(n), pre = keepsspace(n), b = blockof(n);
		if (b !== last)
			blank = true;
		let first = b !== last;
		for (let k = 0; k < s.length; k = nextch(s, k)) {
			const w = !pre && /[ \t\n\f\r]/.test(s[k]);
			if (w && blank)
				continue;
			if (first) {
				r.push([n, k, b, '']);
				first = false;
			}
			r.push([n, nextch(s, k), b, s.slice(k, nextch(s, k))]);
			blank = w;
		}
		if (!first)
			last = b;
		// a blank the block ends with shows nothing
	}
	for (let k = r.length - 1; k > 0; k--)
		if ((k === r.length - 1 || r[k + 1][2] !== r[k][2]) && r[k][3] !== '' && /^[ \t\n\f\r]$/.test(r[k][3]) && N.kind(r[k][0]) !== ELEMENT && !keepsspace(r[k][0]))
			r.splice(k, 1);
	return r;
}
function placeof(l, n, o) {	// which of l is at n, o or the last before it
	let lo = 0, hi = l.length;
	while (lo < hi) {
		const m = lo + hi >> 1;
		if (pointcmp(l[m][0], l[m][1], n, o) <= 0)
			lo = m + 1;
		else
			hi = m;
	}
	return Math.max(0, lo - 1);
}
// a rectangle as if text ran across, its lines down: what node i's writing
// mode makes of one (of no height or no width, a caret)
function asacross(i, q) {
	const e = N.kind(i) === ELEMENT ? i : N.parent(i) || (W[i] && W[i].host ? idof(W[i].host) : 0);	// (a shadow tree's, as its host's)
	const wm = e && N.computed(e, 'writing-mode') || '';
	if (!/^(vertical|sideways)/.test(wm))
		return q;
	return new DOMRect(wm === 'sideways-lr' ? -q.bottom : q.top, /-rl$/.test(wm) ? -q.right : q.left, q.height, q.width);
}
function caretbox(p) {
	const r = document.createRange(), w = wrap(p[0]), n = p[1];
	const at = (a, b, side) => {	// the edge of what is between them
		r.setStart(w, a);
		r.setEnd(w, b);
		const l = r.getClientRects(), at = side ? l[l.length - 1] : l[0], q = at && asacross(p[0], at);
		return q && q.height ? new DOMRect((side !== (N.computed(N.parent(p[0]), 'direction') === 'rtl')) ? q.right : q.left, q.top, 0, q.height) : null;
	};
	let q = null;
	if (N.kind(p[0]) !== ELEMENT) {
		const s = N.data(p[0]);
		if (p[3] === '')
			q = at(n, nextch(s, n), false);
		q = q || n > 0 && at(prevch(s, n), n, true) || n < s.length && at(n, nextch(s, n), false);
	} else {
		const c = p[3] !== '\ufffc' && w.childNodes[n] || w.childNodes[n - 1];	// (past what is passed as one: its end)
		if (c && c.nodeType === 1 && (q = asacross(p[0], c.getBoundingClientRect())).height)
			q = new DOMRect(c === w.childNodes[n] ? q.left : q.right, q.top, 0, q.height);
	}
	return q || new DOMRect(0, 0, 0, 0);
}
// where a line wraps, a place is at the end of one line and the start of
// the next: [box, node, offset] of the second, null where no line wraps
function wrapbox(l, k, c) {
	const q = l[k + 1];
	if (!q || k < 0 || q[2] !== l[k][2] || q[3] === '' || !c.height)
		return null;
	const b = caretbox(q);
	const mid = (c.top + c.bottom) / 2;	// (lines set closer than their letters are high lie over one another)
	if (!b.height || b.top < mid)
		return null;
	const r = document.createRange(), w = wrap(q[0]), s = q[1] - (q[3] === ' ' && N.kind(q[0]) === ELEMENT ? 0 : q[3].length);
	r.setStart(w, s);
	r.setEnd(w, q[1]);
	const x = asacross(q[0], r.getClientRects()[0] || new DOMRect());
	if (!x.height || x.top < mid)
		return null;
	return [new DOMRect(N.computed(q[2], 'direction') === 'rtl' ? x.right : x.left, x.top, 0, x.height), q[0], s];
}
let wrapped = null;	// [node, offset] of the caret, put at the start of a line that text wrapped onto
let landed = null;	// where moved's answer is, if it is one of those
const atwrap = () => wrapped && SELECTION.focusNode === wrapped[0] && SELECTION.focusOffset === wrapped[1];
function moved(k, l, dir, unit) {
	const n = l.length - 1, on = dir > 0;
	landed = null;
	switch (unit) {
	case 'character':
		return Math.min(n, Math.max(0, k + dir));
	case 'word': {
		const ch = (j) => l[j][3] === '' ? '\n' : l[j][3];
		if (on) {
			k++;
			while (k <= n && !WORDCH.test(ch(k)))
				k++;
			for (const ea = k <= n && EASTWORD.test(ch(k)); k <= n && WORDCH.test(ch(k)) && EASTWORD.test(ch(k)) === ea; k++)	// (a word ends where its script does)
				;
			return Math.min(n, k - 1);
		}
		while (k > 0 && !WORDCH.test(ch(k)))
			k--;
		for (const ea = EASTWORD.test(ch(k)); k > 0 && WORDCH.test(ch(k)) && EASTWORD.test(ch(k)) === ea; k--)
			;
		return k;
	}
	case 'line': case 'lineboundary': {
		let c = caretbox(l[k]);
		const w = atwrap() && wrapbox(l, k, c);
		if (w)
			c = w[0];
		const mid = (c.top + c.bottom) / 2;
		const other = (b) => on ? b.top >= mid && b.bottom > c.bottom + 1 : b.bottom <= mid + 1 && b.top < c.top - 1;
		let j = k;
		for (; j >= 0 && j <= n && Math.abs(j - k) < 4000; j += dir)
			if (other(caretbox(l[j])))
				break;
		if (unit === 'lineboundary') {
			const e = !on && j >= 0 && wrapbox(l, j, caretbox(l[j]));
			if (e) {	// (the line began by wrapping)
				landed = [e[1], e[2]];
				return j;
			}
			return Math.min(n, Math.max(0, j - dir));
		}
		if (j < 0 || j > n)
			return on ? n : 0;
		const b0 = caretbox(l[j]), m0 = (b0.top + b0.bottom) / 2;
		let best = j, dist = Infinity;
		const start = (i) => {	// the line's, if it is wrapped onto
			const e = i >= 0 && wrapbox(l, i, caretbox(l[i])), d = e ? Math.abs(e[0].left - (goalx ?? c.left)) : Infinity;
			if (d < dist) {
				[best, dist] = [i, d];
				landed = [e[1], e[2]];
			}
		};
		if (on)
			start(j - 1);
		for (; j >= 0 && j <= n; j += dir) {
			const b = caretbox(l[j]);
			if (b.top > m0 || b.bottom < m0)
				break;
			const d = Math.abs(b.left - (goalx ?? c.left));
			if (d < dist) {
				[best, dist] = [j, d];
				landed = null;
			}
		}
		if (!on)
			start(j);
		return best;
	}
	case 'sentence': case 'sentenceboundary':
		for (k += dir; k > 0 && k < n && !(/[.!?]/.test(l[on ? k : k][3]) || l[k][3] === ''); k += dir)
			;
		return Math.min(n, Math.max(0, k));
	case 'paragraph': {	// (a line break ends one; the caret keeps its place across)
		const of = parastart(l, k);
		let at = 0;
		for (let j = k; ; ) {
			const was = j;
			j = moved(j, l, dir, 'line');
			if (j === was || parastart(l, j) !== of)
				return j;
			wrapped = landed && [wrap(landed[0]), landed[1]];
			if (++at > 4000)
				return j;
		}
	}
	case 'paragraphboundary':
		if (!on)
			return parastart(l, k);
		while (k < n && !(l[k + 1][3] === '' || l[k + 1][3] === ' ' && N.kind(l[k + 1][0]) === ELEMENT))
			k++;
		return k;
	}
	return on ? n : 0;	// documentboundary
}
// the first place of the paragraph that the one at k is in
function parastart(l, k) {
	while (k > 0 && l[k][3] !== '' && !(l[k][3] === ' ' && N.kind(l[k][0]) === ELEMENT))
		k--;
	return k;
}
let goalx = null;	// where across a line the arrows up and down are going,
let goalat = null;	// while the caret is where they put it, [node, offset]
function selmove(alter, dir, unit, quiet) {
	const n = SELECTION.focusNode;
	if (!n)
		return false;
	const host = edithost(idof(n)), top = host || idof(document.body || document.documentElement);
	const l = places(top);
	if (!l.length)
		return false;
	const vis = dir === 'left' || dir === 'right';
	const rtl = vis && N.computed(blockof(idof(n)) || top, 'direction') === 'rtl';
	const by = dir === 'forward' || dir === 'right' && !rtl || dir === 'left' && rtl ? 1 : -1;
	const f = [idof(n), SELECTION.focusOffset];
	let k;
	if (alter !== 'extend' && !SELECTION.isCollapsed && unit === 'character') {
		const r = SELECTION.getRangeAt(0);
		k = by > 0 ? placeof(l, idof(r.endContainer), r.endOffset) : placeof(l, idof(r.startContainer), r.startOffset);
	} else {
		k = placeof(l, ...f);
		if (by > 0 && k === 0 && pointcmp(l[0][0], l[0][1], ...f) > 0)
			k = -1;
		// (before all that a block has: in that, not at the end of what is before it)
		if (k >= 0 && k + 1 < l.length && N.kind(f[0]) === ELEMENT && l[k + 1][3] === '' && (by > 0 || unit !== 'character' && unit !== 'word') &&
		    wrap(f[0]).contains(wrap(l[k + 1][0])) && !(l[k][2] && wrap(l[k][2]).contains(n)))
			k++;
		const was = k;
		if (goalat && (goalat[0] !== n || goalat[1] !== f[1]))
			goalx = null;
		if ((unit === 'line' || unit === 'paragraph') && goalx === null && k >= 0) {
			const c = caretbox(l[k]), w = atwrap() && wrapbox(l, k, c);
			goalx = (w ? w[0] : c).left;
		}
		k = moved(Math.max(k, unit === 'character' ? k : 0), l, by, unit);
		if (unit !== 'line' && unit !== 'paragraph')
			goalx = null;
		if (k === was && !landed && !(alter !== 'extend' && !SELECTION.isCollapsed))
			return true;
	}
	const [a, o] = landed ?? l[k];
	wrapped = landed && [wrap(a), o];
	landed = null;
	goalat = [wrap(a), o];
	if (alter === 'extend') {
		if (!quiet && SELECTION.isCollapsed && !fire(n, 'selectstart', {bubbles: true, cancelable: true}))
			return true;
		SELECTION.extend(wrap(a), o);
	} else
		SELECTION.collapse(wrap(a), o);
	return true;
}
// made to cover the word, sentence, block or document it is in: Range's
// own, not of a standard, and within its own tree
function expandrange(r, unit) {
	unit = str(unit);
	if (!/^(word|sentence|block|document)$/.test(unit))
		return;
	const s = idof(r.startContainer), top = treeroot(s);
	if (unit === 'document') {
		r.selectNodeContents(wrap(top));
		return;
	}
	const b = blockof(s) || top;
	const l = textlist(b).filter((n) => n > 0 && (blockof(n) || top) === b && visible(n));
	if (!l.length)
		return;
	const put = (n, o) => {	// where in the text a point is: -1, before it all
		let at = 0;
		for (const t of l) {
			if (pointcmp(t, 0, n, o) > 0)
				return at;
			if (t === n)
				return at + o;
			at += N.data(t).length;
		}
		return at;
	};
	const all = l.map((n) => N.data(n)).join('');
	let f = put(s, r.startOffset), t = Math.max(f, put(idof(r.endContainer), r.endOffset));
	if (unit === 'block')
		(f = 0, t = all.length);
	else {
		const segs = [...new Intl.Segmenter(undefined, {granularity: unit}).segment(all)];
		const first = segs.findLast((g) => g.index <= f && g.index < all.length);
		const last = segs.find((g) => g.index + g.segment.length >= t && g.index + g.segment.length > f);
		f = first ? first.index : f;
		t = last ? last.index + last.segment.length : t;
	}
	const at = (k, end) => {
		for (const n of l) {
			const m = N.data(n).length;
			if (end ? k <= m : k < m)
				return [wrap(n), k];
			k -= m;
		}
		return [wrap(l[l.length - 1]), N.data(l[l.length - 1]).length];
	};
	r.setStart(...at(f, false));
	r.setEnd(...at(t, true));
}
function movecaret(name, extend, ctrl) {
	const alter = extend ? 'extend' : 'move';
	switch (name) {
	case 'ArrowLeft':	return selmove(alter, 'left', ctrl ? 'word' : 'character');
	case 'ArrowRight':	return selmove(alter, 'right', ctrl ? 'word' : 'character');
	case 'ArrowUp':	return selmove(alter, 'backward', ctrl ? 'paragraph' : 'line');
	case 'ArrowDown':	return selmove(alter, 'forward', ctrl ? 'paragraph' : 'line');
	case 'Home':	return selmove(alter, 'backward', ctrl ? 'documentboundary' : 'lineboundary');
	case 'End':	return selmove(alter, 'forward', ctrl ? 'documentboundary' : 'lineboundary');
	}
	return false;
}

// ---- contenteditable ----

// (none of them to who hears it outside the shadow tree they are in)
hidden(InputEvent.prototype, {getTargetRanges() {
	strictly(this, InputEvent);
	const at = this.currentTarget;
	return (TARGETS.get(this) || []).filter((r) => {
		const top = treeroot(idof(r.startContainer));
		if (!isnode(at) || !(W[top] instanceof ShadowRoot))
			return top === 1 || !(W[top] instanceof ShadowRoot);
		for (let i = treeroot(idof(at)); ; i = treeroot(idof(W[i]._host)))
			if (i === top || !(W[i] instanceof ShadowRoot))
				return i === top;
	});
}});
// where a selection that takes in whole elements begins and ends in what
// is in them, as a browser says it (deeper: not into what is not edited)
function deepends(r) {
	const into = (n) => N.kind(n) === ELEMENT && !VOIDS.has(N.name(n)) && !(N.ns(n) === 0 && lowascii(N.attr(n, 'contenteditable') || '') === 'false');
	let a = idof(r.startContainer), ao = r.startOffset, b = idof(r.endContainer), bo = r.endOffset;
	while (N.kind(a) === ELEMENT) {
		const c = N.children(a, false)[ao];
		if (!c || N.kind(c) !== TEXT && !into(c))
			break;
		(a = c, ao = 0);
	}
	while (N.kind(b) === ELEMENT) {
		const c = N.children(b, false)[bo - 1];
		if (!c || N.kind(c) !== TEXT && !into(c))
			break;
		(b = c, bo = N.kind(c) === TEXT ? N.data(c).length : N.children(c, false).length);
	}
	return {startContainer: wrap(a), startOffset: ao, endContainer: wrap(b), endOffset: bo};
}

function richkey(host, name, shift, ctrl, alt, chars) {
	if (!SELECTION.focusNode || !wrap(host).contains(SELECTION.focusNode)) {
		if (!/^(Arrow|Home|End|Backspace|Delete|Enter)/.test(name) && !chars && lower(name) !== 'a')
			return false;
		const l = places(host);
		l.length ? SELECTION.collapse(wrap(l[0][0]), l[0][1]) : SELECTION.collapse(wrap(host), 0);
	}
	if (/^Arrow|^Home$|^End$/.test(name))
		return movecaret(name, shift, ctrl);
	goalx = null;
	if (ctrl && lower(name) === 'a') {
		if (fire(SELECTION.focusNode, 'selectstart', {bubbles: true, cancelable: true}))
			SELECTION.selectAllChildren(wrap(host));
		return true;
	}
	if (ctrl && !alt) {
		const k = lower(name), c = {b: 'bold', i: 'italic', u: 'underline'}[k];
		if (c)
			return richformat(host, c, 'format' + c[0].toUpperCase() + c.slice(1));
		if (k === 'z' || k === 'y')
			return richundo(host, k === 'y' || shift);
	}
	switch (name) {
	case 'Backspace':	return richedit(host, ctrl ? 'deleteWordBackward' : 'deleteContentBackward', null);
	case 'Delete':	return richedit(host, ctrl ? 'deleteWordForward' : 'deleteContentForward', null);
	case 'Enter':	return richedit(host, shift || (N.attr(host, 'contenteditable') || '').toLowerCase() === 'plaintext-only' ? 'insertLineBreak' : 'insertParagraph', null);
	}
	return chars ? richedit(host, 'insertText', name) : false;
}
function richformat(host, c, type) {
	const h = wrap(host), ev = {bubbles: true, composed: true, inputType: type, data: null};
	if (!editcmds().enabled(c))
		return false;
	if (fire(h, 'beforeinput', Object.assign({cancelable: true}, ev), InputEvent)) {
		keepundo(h, () => editcmds().act(c, ''));
		fire(h, 'input', ev, InputEvent);
	}
	return true;
}
function richundo(host, again) {
	const h = wrap(host), ev = {bubbles: true, composed: true, inputType: again ? 'historyRedo' : 'historyUndo', data: null}, l = again ? REDO : UNDO;
	if (lastundo(l, host) && fire(h, 'beforeinput', Object.assign({cancelable: true}, ev), InputEvent) && rework(l, host))
		fire(h, 'input', ev, InputEvent);
	return true;
}
function richedit(host, type, data) {
	const h = wrap(host), ev = {bubbles: true, composed: true, inputType: type, data};
	const del = type.startsWith('delete');
	let r = SELECTION.getRangeAt(0);
	if (del && r.collapsed) {
		const l = places(host), k = placeof(l, idof(r.startContainer), r.startOffset);
		const j = l.length ? moved(k, l, type.endsWith('Forward') ? 1 : -1, type.includes('Word') ? 'word' : 'character') : k;
		if (l.length && j !== k) {
			const [a, b] = j < k ? [l[j], l[k]] : [l[k], l[j]];
			r = document.createRange();
			r.setStart(wrap(a[0]), a[1]);
			r.setEnd(wrap(b[0]), b[1]);
			if (!type.includes('Word') && a[0] !== b[0] && a[2] === b[2] && b[1] > 0 && N.kind(b[0]) !== ELEMENT)
				r.setStart(wrap(b[0]), prevch(N.data(b[0]), b[1]));
		}
	}
	const told = trusted(new InputEvent('beforeinput', Object.assign({cancelable: true}, ev)));
	TARGETS.set(told, [new StaticRange(del && !SELECTION.isCollapsed ? deepends(r) : {startContainer: r.startContainer, startOffset: r.startOffset, endContainer: r.endContainer, endOffset: r.endOffset})]);
	if (!dispatch(h, told))
		return true;
	if (!h.isConnected || !h.contains(r.startContainer) || !h.contains(r.endContainer))
		return true;
	if (del && r.collapsed && type.includes('Word'))
		return true;
	SELECTION.setBaseAndExtent(r.startContainer, r.startOffset, r.endContainer, r.endOffset);
	const cmd = del ? type.endsWith('Forward') ? 'forwarddelete' : 'delete' : type === 'insertLineBreak' ? 'insertlinebreak' : type === 'insertParagraph' ? 'insertparagraph' : 'inserttext';
	keepundo(h, () => editcmds().act(cmd, data ?? ''));
	fire(h, 'input', ev, InputEvent);
	return true;
}

// ---- Tab ----

let navfrom = null;	// where Tab goes on from, with nothing focused: what lost the focus, or a Range where a click, a fragment or what is gone was
function navpoint(n, o) {
	navfrom = document.createRange();
	navfrom.setStart(wrap(n), o);
	navfrom.collapse(true);
}
var navnew;	// that is newer than the focus: a place clicked in what has it, or a fragment gone to
// what is about to go (or not be shown) has the focus: Tab goes on from its place
function navgone(i) {
	const p = N.parent(i);
	navnew = false;
	// (what a slot or a shadow tree has is not in the document's order: by
	// what Tab came to before it and after)
	if (p && focused && (treeroot(p) !== 1 && !framedoc(p) || W[p] && W[p]._shadowroot)) {
		const l = taborder(rootel(), focused).map((x) => typeof x === 'string' ? parseInt(x.slice(1)) : x), k = l.indexOf(focused);
		if (k >= 0) {
			navfrom = {before: l.slice(0, k), after: l.slice(k + 1)};
			return;
		}
	}
	if (p)
		navpoint(p, N.children(p, false).indexOf(i));
}
const tabindexof = (i) => hastab(i) ? parseInt(N.attr(i, 'tabindex')) : 0;
const FLATTOPS = (i) => {	// what i shows below it: its shadow tree, what a slot is given, or its children
	const sr = W[i] && W[i]._shadowroot || null;
	if (sr)
		return N.children(idof(sr), true);
	if (N.name(i) === 'slot' && N.ns(i) === 0) {
		const a = wrap(i).assignedElements();
		if (a.length)
			return a.map(idof);
	}
	return N.children(i, true);
};
function tabstop(i) {
	if (N.name(i) === 'option' && !optionstop(i))
		return false;
	if (!canfocus(i) && !(userscroller(i) && !N.descendants(i, 'name', '*').some((k) => tabstop(k))) || tabindexof(i) < 0 || isdisabledctl(i) || !shownbox(i))
		return false;
	if (N.computed(i, 'visibility') !== 'visible')
		return false;
	const nm = N.name(i);
	if (nm === 'summary' && !hastab(i))
		return N.name(N.parent(i)) === 'details' && N.children(N.parent(i), true).find((c) => N.name(c) === 'summary') === i;
	if (nm.includes('-') && !hastab(i) && (N.attr(i, 'contenteditable') ?? 'false') === 'false')
		return false;
	if (W[i] && W[i]._shadowroot && !hastab(i) && !['a', 'button', 'input', 'select', 'textarea'].includes(nm))
		return false;
	if (W[i] && W[i]._shadowroot && W[i]._shadowroot._delegates)
		return false;
	if (nm === 'input' && lowertype(i) === 'radio' && (N.attr(i, 'name') || '') !== '') {
		const g = radiogroup(i).filter((r) => !isdisabled(r) && shownbox(r)), on = g.find((r) => N.attr(r, 'checked') !== null);
		if (!on && focused && focused !== i && g.includes(focused))
			return false;
		return (on || g[0] || i) === i;
	}
	return true;
}
const isdisabledctl = (i) => ['input', 'select', 'textarea', 'button'].includes(N.name(i)) && N.ns(i) === 0 && isdisabled(i);
// the children of a container in the order they are read in (CSS Display 4
// 5): as its reading-flow lays them out, and each its reading-order
function readorder(i, kids) {
	const f = N.computed(i, 'reading-flow');
	if (!f || f === 'normal' || kids.length < 2)
		return kids;
	const num = (k, p) => parseInt(N.computed(k, p)) || 0;
	const d = N.computed(i, 'display') || '', flex = /flex/.test(d), grid = /grid/.test(d);
	const at = kids.map((k, n) => {
		const r = wrap(k).getBoundingClientRect();
		return {k, n, ro: num(k, 'reading-order'), o: num(k, 'order'), x: r.left, y: r.top, r};
	});
	const vert = !/^horizontal/.test(N.computed(i, 'writing-mode')), rtl = N.computed(i, 'direction') === 'rtl' ? -1 : 1;
	const blk = /-rl$/.test(N.computed(i, 'writing-mode')) ? -1 : 1;
	const inl = (q) => (vert ? q.r.top : q.r.left) * rtl, blo = (q) => (vert ? q.r.left * blk : q.r.top);
	let by = () => 0;
	if (f === 'flex-visual' && flex) {
		const col = /^column/.test(N.computed(i, 'flex-direction'));
		by = col ? (a, b) => inl(a) - inl(b) || blo(a) - blo(b) : (a, b) => blo(a) - blo(b) || inl(a) - inl(b);
	} else if (f === 'flex-flow' && flex)
		by = (a, b) => a.o - b.o;
	else if (f === 'grid-rows' && grid)
		by = (a, b) => blo(a) - blo(b) || inl(a) - inl(b);
	else if (f === 'grid-columns' && grid)
		by = (a, b) => inl(a) - inl(b) || blo(a) - blo(b);
	else if (f === 'grid-order' && grid)
		by = (a, b) => a.o - b.o;
	return at.sort((a, b) => a.ro - b.ro || by(a, b) || a.n - b.n).map((q) => q.k);
}
// what Tab stops at under top, in its order: each scope (a shadow tree, a
// slot, an open popover after its invoker) whole where its owner is; from,
// though Tab does not stop at it, is in its place among them
let ASIDE = new Set();	// of those, what is an open popover's, put after its invoker
function taborder(top, from) {
	const POPAT = new Map();	// an open popover to its invoker
	for (const [i, p] of POPS)
		if (p.invoker && popshowing(i) && connected(p.invoker) && !wrap(i).contains(wrap(p.invoker)))
			POPAT.set(i, p.invoker);
	const out = [];
	ASIDE = new Set();
	const marks = N.computed(rootel(), '\0anymarkers') === '1';
	const scope = (kids, own, aside) => {
		const l = [];
		const walk = (i) => {
			if (POPAT.has(i) && i !== own)
				return;
			if (N.kind(i) !== ELEMENT || N.attr(i, 'inert') !== null || N.computed(i, 'display') === 'none')
				return;
			const sr = W[i] && W[i]._shadowroot, slot = N.name(i) === 'slot' && N.ns(i) === 0, stop = i === from || tabstop(i);
			const inner = sr || slot;
			const t = tabindexof(i);
			const pop = [...POPAT].filter(([, v]) => v === i).map(([p]) => p);
			// its scroll markers are one stop, before it or after, its scroll buttons each (as "m" or "b", it, and which)
			const mg = marks ? N.computed(i, 'scroll-marker-group') : 'none', mk = /before|after/.test(mg) && N.computed(i, '\0markers') !== '';
			if (mk && /before/.test(mg))
				l.push([t, 'm' + i, true, false, []]);
			if (marks)
				for (const b of N.computed(i, '\0sbuttons').split(' ').filter((x) => x))
					l.push([t, 'b' + i + ' ' + b, true, false, []]);
			if (stop || inner || pop.length)
				l.push([t, i, stop, inner, pop]);
			if (!inner)
				for (const c of readorder(i, N.children(i, true)))
					walk(c);
			if (mk && /after/.test(mg))
				l.push([t, 'm' + i, true, false, []]);
		};
		for (const k of kids)
			walk(k);
		const pos = l.filter((e) => e[0] > 0).sort((a, b) => a[0] - b[0]);
		for (const [t, i, stop, inner, pop] of [...pos, ...l.filter((e) => e[0] <= 0)]) {
			if (stop) {
				out.push(i);
				if (aside)
					ASIDE.add(i);
			}
			if (inner && (t >= 0 || inner && !hastab(i) || fgowner(i) || from && flatin(from, i)))
				scope(readorder(i, FLATTOPS(i)), 0, aside);
			for (const p of pop) {
				if (tabstop(p) || p === from) {
					out.push(p);
					ASIDE.add(p);
				}
				scope(readorder(p, N.children(p, true)), p, true);
			}
		}
	};
	scope([top], 0, false);
	return out;
}

// ---- focusgroup: arrows go from item to item, and Tab stops at one of them ----

const FGROUPS = {toolbar: [1, false], tablist: [1, true], radiogroup: [3, true], listbox: [2, false], menu: [2, true], menubar: [1, true], feed: [2, false]};
const FGLAST = new WeakMap();	// a focusgroup to its item that last had the focus
// what i's focusgroup attribute makes it: null for nothing, or {axes: 1 inline, 2 block; wrap, memory}, {none}
function fgof(i) {
	const v = N.attr(i, 'focusgroup');
	if (v === null)
		return null;
	const t = lowascii(v).split(/[\t\n\f\r ]+/).filter((x) => x);
	if (t.includes('none'))
		return {none: true};
	const b = t.find((x) => FGROUPS[x]);
	if (!b)
		return null;
	let [axes, wrap] = FGROUPS[b];
	const inl = t.includes('inline'), blk = t.includes('block');
	if (inl || blk)
		axes = (inl ? 1 : 0) | (blk ? 2 : 0);
	if (t.includes('nowrap'))
		wrap = false;
	else if (t.includes('wrap'))
		wrap = true;
	return {axes, wrap, memory: !t.includes('nomemory')};
}
const toplayered = (i) => popshowing(i) || N.name(i) === 'dialog' && ismodal(i) || FULLSCREENS.includes(W[i]);
function fgowner(i) {	// the focusgroup i is an item of, or 0
	const own = fgof(i);
	if (own && own.none)
		return 0;
	for (let p = i; p; ) {
		if (N.kind(p) === ELEMENT && toplayered(p))
			return 0;
		p = flatup(p);
		if (!p || N.kind(p) !== ELEMENT)
			continue;
		const g = fgof(p);
		if (g)
			return g.none ? 0 : p;
	}
	return 0;
}
function fgfocused(i) {
	const o = fgowner(i);
	if (o)
		FGLAST.set(wrap(o), i);
}
function fgitems(o, from) {
	return taborder(o, from).filter((i) => i !== o && !ASIDE.has(i) && fgowner(i) === o);
}
// whether i has a use for the arrows of its own along axis (1 across, 2 down)
function ownarrows(i, axis) {
	const nm = N.name(i), t = nm === 'input' ? lowertype(i) : '';
	if (edithost(i) || istextfield(i) || nm === 'select' || t === 'range' || t === 'radio' || (nm === 'audio' || nm === 'video') && N.attr(i, 'controls') !== null || nm === 'iframe')
		return true;
	const w = wrap(i);
	return !!(axis & 1) && /auto|scroll/.test(N.computed(i, 'overflow-x')) && w.scrollWidth > w.clientWidth ||
		!!(axis & 2) && /auto|scroll/.test(N.computed(i, 'overflow-y')) && w.scrollHeight > w.clientHeight;
}
function fgkey(i, name) {
	const o = fgowner(i);
	if (!o || !/^Arrow|^Home$|^End$/.test(name))
		return false;
	const g = fgof(o), across = name === 'ArrowLeft' || name === 'ArrowRight';
	if (ownarrows(i, /^Arrow/.test(name) ? across ? 1 : 2 : 3))
		return false;
	let to;
	const l = fgitems(o, i), real = l.filter((x) => tabstop(x) || tabindexof(x) >= 0);
	if (name === 'Home' || name === 'End')
		to = name === 'Home' ? real[0] : real[real.length - 1];
	else {
		const wm = N.computed(i, 'writing-mode'), vert = !/^horizontal/.test(wm);
		const inline = across !== vert;
		if (!(g.axes & (inline ? 1 : 2)))
			return false;
		let on = name === 'ArrowRight' || name === 'ArrowDown';
		if (inline && (N.computed(i, 'direction') === 'rtl') !== (wm === 'sideways-lr') || !inline && vert && /-rl$/.test(wm))
			on = !on;
		if (l.indexOf(i) < 0)
			return false;
		for (let k = l.indexOf(i) + (on ? 1 : -1); ; k += on ? 1 : -1) {
			if (k < 0 || k >= l.length) {
				if (!g.wrap)
					break;
				k = on ? 0 : l.length - 1;
			}
			if (l[k] === i || real.includes(l[k])) {
				to = l[k];
				break;
			}
		}
	}
	if (to && to !== i)
		wrap(to).focus();
	return true;
}
// of l, Tab's stops, what is left when each run of a focusgroup's items has one
function fgstops(l, from) {
	const own = l.map((i) => typeof i === 'string' ? 0 : ASIDE.has(i) ? -1 : fgowner(i));
	if (!own.some((o) => o > 0))
		return l;
	const drop = new Set();
	for (let k = 0; k < l.length; ) {
		const o = own[k];
		if (o <= 0) {
			k++;
			continue;
		}
		const run = [];
		for (; k < l.length && (own[k] === o || own[k] === -1); k++)
			if (own[k] === o)
				run.push(l[k]);
		const at = run.indexOf(from), last = fgof(o).memory ? FGLAST.get(wrap(o)) : 0;
		let keep;
		if (at >= 0)
			keep = ownarrows(from, 3) ? [run[at - 1], from, run[at + 1]] : [from];
		else
			keep = [run.includes(last) ? last : run.find((i) => N.attr(i, 'focusgroupstart') !== null) || run[0]];
		for (const i of run)
			if (!keep.includes(i))
				drop.add(i);
	}
	return l.filter((i) => !drop.has(i));
}
function tabto(back) {
	if (spacedown)	// (let go of, wherever the focus goes)
		spacedown = 0, markactive(0);
	if (focused && datetab(focused, back))
		return true;
	const r = focused ? FRAMERECS.get(focused) : null, d = focused ? framedoc(focused) : 0;
	if (!back && r && r.doc && tabin(r, false))	// (a frame that has the focus itself: what is in it comes next)
		return true;
	return tabfrom(d || 1, focused, back);
}
// into frame r's page: its first stop, or its last; false if it has none
function tabin(r, back) {
	const de = idof(r.doc.documentElement);
	if (!de)
		return false;
	const l = fgstops(taborder(de, 0), 0).filter((x) => typeof x === 'number');
	if (!l.length)
		return false;
	tabstopat(back ? l[l.length - 1] : l[0], back);
	return true;
}
// the stop taken; of a frame, what is in it
function tabstopat(i, back) {
	const r = FRAMERECS.get(i);
	if (r && r.doc && tabin(r, back))
		return;
	const w = wrap(i);
	w.focus();
	if (focused === i && istextfield(i) && !istextarea(i)) {
		const n = rawvalue(i).length;
		putsel(i, 0, n);
	}
	if (back && DATEPARTS[N.name(i) === 'input' ? lowertype(i) : ''] )
		DATING.set(i, {at: DATEPARTS[lowertype(i)].length - 1, typed: '', p: (DATING.get(i) || {p: {}}).p, value: w.value});
}
// the stop after i, or before it, in document d; past its last, of a
// frame's, what comes after the frame
function tabfrom(d, i, back) {
	const de = idof(W[d].documentElement);
	if (!de)
		return false;
	const mf = markfocused(), of = (x) => typeof x === 'string' ? parseInt(x.slice(1)) : x;
	const from = mf ? mf.name === 'scroll-marker' ? 'm' + mf.of : 'b' + mf.i + ' ' + mf.name : i && indocument(i) ? navnew && navfrom instanceof Range && navfrom.startContainer.isConnected ? 0 : i : typeof navfrom === 'number' && connected(navfrom) ? navfrom : 0;
	const l = fgstops(taborder(de, of(from)), of(from)), r = d === 1 ? null : FRAMEDOCS.get(d);
	if (!l.length)
		return r ? tabfrom(framedoc(r.el) || 1, r.el, back) : false;
	let k;
	const at = l.indexOf(from);
	if (at >= 0)
		k = at + (back ? -1 : 1);
	else if (!from && navfrom instanceof Range && navfrom.startContainer.isConnected) {
		const [a, o] = [idof(navfrom.startContainer), navfrom.startOffset];
		const after = (s) => ((x) => pointcmp(N.parent(x), N.children(N.parent(x), false).indexOf(x), a, o) >= 0)(of(s));
		const own = l.indexOf(i);
		if (own >= 0 && wrap(i).contains(navfrom.startContainer)) {	// (in what has the focus: what is in that, and then as from it)
			const inn = (x) => of(x) !== i && wrap(i).contains(wrap(of(x)));
			k = back ? l.findLastIndex((x) => inn(x) && !after(x)) : l.findIndex((x) => inn(x) && after(x));
			if (k < 0)
				k = back ? own - 1 : Math.max(own, l.findLastIndex(inn)) + 1;
			if (k < 0)
				k = -2;
		} else
			k = back ? l.findLastIndex((x) => !after(x)) : l.findIndex(after);
		if (k === -1)
			k = back ? -1 : l.length;
	} else if (!from && navfrom && navfrom.after) {
		const in0 = back ? navfrom.before.findLast((x) => l.includes(x)) : navfrom.after.find((x) => l.includes(x));
		k = in0 === undefined ? back ? -1 : l.length : l.indexOf(in0);
	} else if (from) {
		// (from in no order: the next, or the one before, in the document)
		const c = (x) => wrap(of(from)).compareDocumentPosition(wrap(of(x)));
		k = back ? l.findLastIndex((x) => c(x) & 2) : l.findIndex((x) => c(x) & 4);
		if (k < 0)
			k = back ? -1 : l.length;
	} else
		k = back ? l.length - 1 : 0;
	if (k < 0 || k >= l.length) {
		if (r)
			return tabfrom(framedoc(r.el) || 1, r.el, back);
		if (focused)
			wrap(focused).blur();
		navfrom = null;
		return true;
	}
	if (typeof l[k] === 'string') {	// (of the markers, the current one)
		const i = of(l[k]);
		if (l[k][0] === 'b')
			markfocus(i, l[k].slice(l[k].indexOf(' ') + 1), i, true);
		else {
			const {list, cur} = markersof(i);
			markfocus(cur || list[0], 'scroll-marker', i, true);
		}
		return true;
	}
	tabstopat(l[k], back);
	return true;
}

// ---- scrolling ----

function scrollkey(i, name, shift, ctrl) {
	let dx = 0, dy = 0;
	const [vw, vh] = N.viewport();
	let box = 0;
	for (let p = i; p && N.kind(p) === ELEMENT && p !== rootel(); p = N.parent(p)) {
		const w = wrap(p);
		if (/auto|scroll/.test(N.computed(p, 'overflow-y') + N.computed(p, 'overflow-x')) && p !== idof(document.body) &&
		    (w.scrollHeight > w.clientHeight || w.scrollWidth > w.clientWidth)) {
			box = p;
			break;
		}
	}
	const h = box ? wrap(box).clientHeight : vh, w = box ? wrap(box).clientWidth : vw, page = Math.max(h * 0.875, h - 40);
	switch (name) {
	case 'ArrowDown':	dy = 40; break;
	case 'ArrowUp':	dy = -40; break;
	case 'ArrowRight':	dx = 40; break;
	case 'ArrowLeft':	dx = -40; break;
	case ' ':	dy = shift ? -page : page; break;
	case 'PageDown':	dy = page; break;
	case 'PageUp':	dy = -page; break;
	case 'Home':	dy = -1e7; break;
	case 'End':	dy = 1e7; break;
	default:
		return false;
	}
	const o = box ? wrap(box) : document.scrollingElement || document.documentElement;
	if (!o)
		return false;
	const was = [o.scrollLeft, o.scrollTop];
	pagekey = name === ' ' || name.startsWith('Page') ? 8 : 0;
	try {	// (Home and End go to a place: scroll-state(scrolled) is none after)
		if (Math.abs(dy) === 1e7)
			o.scrollTo(o.scrollLeft, dy);
		else
			o.scrollBy(dx, dy);
	} finally { pagekey = 0; }
	return was[0] !== o.scrollLeft || was[1] !== o.scrollTop;
}

// ---- the pointer's button ----

let nomouse = false, dragged = false;	// (dragged: the button coming up ended a drag)
let downat = 0, downx = 0, downy = 0;	// where it went down, until it comes up
let clicks = 0, clickedat = 0, clickplace = [0, 0], clickheld = 0;	// clicks one on another, soon after, with the same keys held
let dragging = false;	// text is selected from there as it moves
function pointinit(x, y, buttons) {
	const [, , sx, sy] = N.viewport();
	return {bubbles: true, cancelable: true, composed: true, view: G, detail: clicks, clientX: x - sx, clientY: y - sy,
		pageX: x, pageY: y, screenX: x - sx, screenY: y - sy, x: x - sx, y: y - sy, button: 0, buttons: buttons | othersheld,
		shiftKey: !!(held & 1), ctrlKey: !!(held & 2), altKey: !!(held & 4), metaKey: !!(held & 8)};
}
function pressevent(i, type, init) {
	const ev = trusted(new MouseEvent(type, init));
	PRESSED.add(ev);
	return dispatch(wrap(i), ev);
}
let activemark = 0;	// a control :active though the pointer is not down on it
function markactive(i) {
	if (activemark && activemark !== i)
		N.delattr(activemark, '\0active');
	if (i && activemark !== i)
		N.setattr(i, '\0active', '');
	activemark = i;
}
function press(i, x, y) {
	if (!i || downat)
		return false;
	const now = N.now();
	clicks = now - clickedat < 500 && clickheld === (held & 15) && Math.abs(x - clickplace[0]) < 5 && Math.abs(y - clickplace[1]) < 5 ? clicks + 1 : 1;
	[clickedat, clickplace, clickheld] = [now, [x, y], held & 15];
	activated = now;
	capturing();
	boundary(i, {...pointinit(x, y, 0), detail: 0});
	lastat = [x, y];
	if (!indocument(i))
		return true;
	[downat, downx, downy] = [i, x, y];
	const init = pointinit(x, y, 1);
	if (othersheld)
		i = rawmove(i, i, init) || i;
	nomouse = !fire(wrap(i), othersheld ? 'pointermove' : 'pointerdown', Object.assign({}, init, {detail: 0}), PointerEvent);
	pressed(i, init.x, init.y);
	if (!indocument(i))	// (what is not there any more is no popover's nor outside one: as Chromium has it)
		pressedpop = -1;
	const lift = draggableat(i);
	for (let p = i; p && N.kind(p) === ELEMENT; p = N.parent(p))	// (what a label is of is as pressed as it is)
		if (N.name(p) === 'label' && N.ns(p) === 0) {
			const c = wrap(p).control;
			if (c && !c.contains(wrap(i)))
				markactive(idof(c));
			break;
		}
	const was = i;
	downat = (i = stillat(i)) || downat;
	pickerpressed = 0;
	if (nomouse) {	// (then no mousedown or mouseup is told: Pointer Events 11)
		pickerpress(i, false);
		return true;
	}
	if (!i || !pressevent(i, 'mousedown', init) || !indocument(i) || i !== was) {
		if (i && indocument(i))
			pickerpress(i, false);
		return true;
	}
	const f = focusable(i), m = markerat(i, x, y);
	navpoint(i, 0);
	navnew = f !== i && !m;
	if (m) {
		if (focused && W[focused] && (m.name === 'scroll-marker' && !m.tabs || focused !== m.of))
			W[focused].blur();
		if (SELECTION)
			SELECTION.removeAllRanges();
		return false;
	}
	if (f) {
		[pointerfocus, bypointer] = [true, framedoc(f) || 1];
		const was = ctlsel.get(f), had = focused === f;
		try { wrap(f).focus(); } finally { pointerfocus = false; }
		pickerpress(i, true);
		if (!had && istextfield(f) && ctlsel.get(f) !== was) {	// a listener selected in it: left so
			dragging = false;
			return false;
		}
	} else if (focused && W[focused])
		W[focused].blur();
	const had = f && N.name(f) === 'a' && !istextfield(f) ? ctltext : 0;
	dragging = dragpress(lift, i, init.x, init.y) ? false : clickcaret(i, init.x, init.y, clicks);
	if (had)	// (a press on a link selects nothing)
		ctltext = had;
	return false;
}
function release(i, x, y) {
	const from = downat;
	if (!from)
		return false;
	capturing();
	const to = i, at = CAPTURED ? idof(CAPTURED) : i;
	if (at && !drag)
		boundary(at, {...pointinit(x, y, 1), detail: 0});
	downat = 0;
	dragging = false;
	markactive(0);
	N.press(0);	// (nothing is :active as its listeners hear of it)
	if (!i)
		i = indocument(from) ? from : 0;
	if (!i)
		return false;
	const init = pointinit(x, y, 0);
	if (dragrelease(i, init)) {
		pressedpop = presseddialog = 0;
		dragged = true;
		return true;
	}
	let up = CAPTURED ? idof(CAPTURED) : i;
	if (othersheld)
		up = rawmove(up, i, init) || up;
	fire(wrap(up), othersheld ? 'pointermove' : 'pointerup', Object.assign({}, init, {detail: 0}), PointerEvent);
	released(i, init.x, init.y);
	if (stillat(up) && !nomouse)
		pressevent(stillat(up), 'mouseup', init);
	if (pickerpressed && i !== from && indocument(i)) {	// (from the button onto an option: that is chosen)
		const o = idof(wrap(i).closest('option') || document);
		if (o !== 1 && inpicker(o) === pickerpressed && optionworks(o)) {
			optionpicked(o, pickerpressed);
			dragged = true;
		}
	}
	if ((CAPTURED || CAPTURE) && !othersheld) {	// (let go with the last button)
		upon = up;
		CAPTURE = null;
		capturing();
		if (to && indocument(to))
			boundary(to, {...init, detail: 0});
	}
	return false;
}
let upon = 0;	// what had the pointer when its button came up
// the button came up on i; false if a handler would not have what a click does
function clicked(i, x, y, only) {
	let from = i;
	if (!only) {
		if (!downat)
			(N.press(i), press(i, x, y));
		from = downat;
		dragged = false;
		upon = 0;
		release(i, x, y);
		if (ASTOUCH && ASTOUCH.at)
			upon = ASTOUCH.at;
		if (upon && indocument(upon))	// (what had the pointer is what is clicked)
			i = from = upon;
		if (dragged || !indocument(i))
			return false;
		if (from !== i && wrap(i).closest('menuitem') && wrap(from).closest('menuitem, menubar, menulist'))
			from = i;	// (a menu is gone through with the button held)
		if (from !== i)	// what holds both ends is clicked (UI Events 4.3.4)
			for (; from && !wrap(from).contains(wrap(i)); from = N.parent(from))
				;
		if (!from || N.kind(from) !== ELEMENT)
			return false;
	}
	const init = pointinit(x, y, 0), ev = trusted(new PointerEvent('click', {pointerId: ASTOUCH ? ASTOUCH.pointer : 1, pointerType: ASTOUCH ? 'touch' : 'mouse', isPrimary: true, ...init}));
	PRESSED.add(ev);
	const go = dispatch(wrap(from), ev);
	if (clicks === 2 && !only && indocument(from))
		pressevent(from, 'dblclick', init);
	return go;
}
// Another button of the mouse, 1 the middle one and 2 the right: told as
// the first is (one that comes down or up with another held is a move of
// the pointer: Pointer Events 4.1.1.1), its click an auxclick (UI Events),
// and the right one asks for a menu.  It takes the focus and the caret,
// and works nothing.
let othersheld = 0;	// those down, as an event's buttons has them
const OTHERAT = [0, 0, 0], OTHERCLICK = [null, [0, 0, 0, 0], [0, 0, 0, 0]];	// what each went down on; and when, where and how many times
let othernomouse = false, ownmenu = false;
function otherbutton(i, x, y, how, b) {
	if (!i || !OTHERCLICK[b])
		return false;
	const bit = b === 1 ? 4 : 2, c = OTHERCLICK[b], first = !downat && !(othersheld & ~bit), left = downat ? 1 : 0;
	const init = () => ({...pointinit(x, y, left), button: b, detail: c[3]});
	const bare = (o) => ({...o, detail: 0});
	const click = (type, o) => {
		const ev = trusted(new PointerEvent(type, {pointerId: 1, pointerType: 'mouse', isPrimary: true, ...o}));
		PRESSED.add(ev);
		return ev;
	};
	activated = N.now();
	capturing();
	if (how) {
		const again = activated - c[0] < 500 && Math.abs(x - c[1]) < 5 && Math.abs(y - c[2]) < 5;
		OTHERCLICK[b] = [activated, x, y, again ? c[3] + 1 : 1];
		c[3] = OTHERCLICK[b][3];
		boundary(CAPTURED ? idof(CAPTURED) : i, bare(pointinit(x, y, left)));
		lastat = [x, y];
		if (!indocument(i))
			return false;
		othersheld |= bit;
		OTHERAT[b] = i;
		ownmenu = false;
		const o = init();
		if (!first)
			rawmove(CAPTURED ? idof(CAPTURED) : i, i, o);
		const go = fire(wrap(CAPTURED || i), first ? 'pointerdown' : 'pointermove', bare(o), PointerEvent);
		if (first)
			othernomouse = !go;
		pressed(i, o.clientX, o.clientY);
		i = stillat(i);
		if (i && !othernomouse && pressevent(i, 'mousedown', o) && indocument(i)) {
			const f = focusable(i);
			if (f) {
				[pointerfocus, bypointer] = [true, framedoc(f) || 1];
				try { wrap(f).focus(); } finally { pointerfocus = false; }
			} else if (focused && W[focused])
				W[focused].blur();
			if (wrap(i).isContentEditable)
				clickcaret(i, o.clientX, o.clientY, 1);
		}
		i = stillat(i);
		if (b === 2 && i)
			ownmenu = !dispatch(wrap(i), click('contextmenu', bare(init())));
		return ownmenu;	// (then the host has none to show)
	}
	const from = OTHERAT[b];
	if (!(othersheld & bit))
		return false;
	othersheld &= ~bit;
	OTHERAT[b] = 0;
	const o = init();
	let at = CAPTURED ? idof(CAPTURED) : i;
	boundary(at, bare(pointinit(x, y, left)));
	if (!first)
		at = rawmove(at, i, o) || at;
	fire(wrap(at), first ? 'pointerup' : 'pointermove', bare(o), PointerEvent);
	if (!ownmenu)
		released(i, o.clientX, o.clientY);
	if (stillat(at) && !othernomouse)
		pressevent(stillat(at), 'mouseup', o);
	let to = i;
	if (first && (CAPTURED || CAPTURE)) {
		to = at;
		CAPTURE = null;
		capturing();
		if (indocument(i))
			boundary(i, bare(init()));
	} else
		for (to = from; to && !wrap(to).contains(wrap(i)); to = N.parent(to))
			;
	if (to && indocument(to) && N.kind(to) === ELEMENT)
		dispatch(wrap(to), click('auxclick', init()));
	return false;
}
function dragcaret(i, x, y) {
	const at = SELECTION.focusNode && caretat(i, x, y);
	if (at)
		SELECTION.extend(wrap(at[0]), at[1]);
}

// ---- scroll markers and buttons (CSS Overflow 5 3): the focus, and the arrows ----

// what has the focus of its scroller: its element, which it is, its scroller
let MARKFOCUS = null;
function markerat(i, x, y) {
	const s = i ? N.computed(i, '\0markerat ' + Math.floor(x) + ' ' + Math.floor(y)) : '';
	if (!s)
		return null;
	const [name, of, tabs] = s.split(' ');
	return {name, of: +of, tabs: !!tabs};
}
// the scroller is what the page sees with the focus
function markfocus(i, name, of, ring) {
	const was = [pointerfocus, anyfocus];
	[pointerfocus, anyfocus] = [true, of];
	try { wrap(of).focus(); } finally { [pointerfocus, anyfocus] = was; }
	if (focused !== of)
		return;
	MARKFOCUS = {i, name, of};
	N.computed(i, '\0psefocus ' + name + ' ' + of + ' ' + (ring ? 1 : 0));
}
const markfocused = () => MARKFOCUS && focused === MARKFOCUS.of && connected(MARKFOCUS.i) ? MARKFOCUS : null;
function markclicked(i, m) {
	if (m.name.startsWith('column-')) {	// (Tab goes on from what begins in it)
		const f = +N.computed(i, '\0colfirst ' + m.name.slice(7));
		if (f)
			navpoint(N.parent(f), N.children(N.parent(f), false).indexOf(f));
		return;
	}
	if (m.name !== 'scroll-marker' || m.tabs)
		markfocus(i, m.name, m.of, false);
	else
		navpoint(i, 0);	// (links: Tab goes on from what it leads to)
}
function markactivate(i, name) {
	const r = N.computed(i, '\0activate ' + name).split(' ');
	if (r[0] === 'page')
		N.scroll(+r[1], +r[2]), noteScroll(0);
	else if (+r[0])
		noteScroll(+r[0]);
	atframe();
}
// the elements whose markers are in scroller i's group, and the current one's
function markersof(i) {
	const l = N.computed(i, '\0markers').trim().split(' ').filter((x) => x), cur = l.find((x) => x[0] === '*');
	return {list: l.map((x) => +x.replace('*', '')), cur: cur ? +cur.slice(1) : 0};
}
// scrolled: in tabs mode the focus goes with the current marker
function marksmoved() {
	const m = markfocused();
	if (!m || m.name !== 'scroll-marker' || !/tabs/.test(N.computed(m.of, 'scroll-marker-group')))
		return;
	const {cur} = markersof(m.of);
	if (cur && cur !== m.i)
		markfocus(cur, m.name, m.of, false);
}
// a key on what has the focus: the arrows go from marker to marker, round
function markkey(name) {
	const m = markfocused();
	if (!m)
		return false;
	if (name === 'Enter' || name === ' ') {
		if (dispatch(wrap(m.i), trusted(new PointerEvent('click', {bubbles: true, cancelable: true, composed: true, view: G}))))
			markactivate(m.i, m.name);
		return true;
	}
	if (m.name !== 'scroll-marker' || !/^Arrow|^Home$|^End$/.test(name))
		return false;
	const l = markersof(m.of).list, at = l.indexOf(m.i);
	if (at < 0)
		return false;
	const wm = N.computed(m.of, 'writing-mode'), rtl = N.computed(m.of, 'direction') === 'rtl', vert = !/^horizontal/.test(wm);
	const back = name === 'ArrowLeft' ? vert ? wm.endsWith('-rl') ? false : true : !rtl :
		name === 'ArrowRight' ? vert ? wm.endsWith('-rl') : rtl :
		name === 'ArrowUp' ? !(vert && rtl) : vert && rtl;
	const k = name === 'Home' ? 0 : name === 'End' ? l.length - 1 : (at + (back ? -1 : 1) + l.length) % l.length;
	markactivate(l[k], 'scroll-marker');
	markfocus(l[k], 'scroll-marker', m.of, true);
	return true;
}

// ---- where a click puts the caret ----

// the place in the text of i nearest x, y (of the viewport)
function caretat(i, x, y) {
	const b = blockof(i) || i;
	let l = places(b);
	if (l.length > 3000)
		l = l.filter((p) => p[0] === i || N.parent(p[0]) === i);
	let best = null, dist = Infinity, was = null;
	const far = (r) => (y < r.top ? r.top - y : y > r.bottom ? y - r.bottom : 0) * 1e4 + Math.abs(r.left - x);
	wrapped = null;
	({left: x, top: y} = asacross(b, new DOMRect(x, y, 0, 0)));
	for (let k = 0; k < l.length; k++) {
		const r = caretbox(l[k]);
		if (!r.height)
			continue;
		const d = far(r);
		if (was && was.bottom <= r.top + 1) {
			const w = wrapbox(l, k - 1, was);
			if (w && far(w[0]) < dist) {
				[best, dist] = [[w[1], w[2]], far(w[0])];
				wrapped = [wrap(w[1]), w[2]];
			}
		}
		if (d < dist) {
			[best, dist] = [l[k], d];
			wrapped = null;
		}
		was = r;
	}
	return best;
}
// true if text is to be selected from there as the pointer moves
function clickcaret(i, x, y, n) {
	if (N.name(i) === 'canvas' && N.ns(i) === 0)	// (its own to draw on)
		return false;
	if (istextfield(i)) {
		const v = rawvalue(i);
		if (n > 1)
			putsel(i, 0, v.length);
		else
			putsel(i, v.length, v.length);
		return false;
	}
	if (N.computed(i, 'user-select') === 'none' || !SELECTION || wrap(i).closest('button, input, select'))
		return false;
	const at = caretat(i, x, y) || (edithost(i) ? [i, 0] : null);	// (an empty one is clicked to be typed in)
	if (!at || !fire(wrap(at[0]), 'selectstart', {bubbles: true, cancelable: true}))
		return false;
	const a = wrap(at[0]);
	if (held & 1 && SELECTION.focusNode) {
		SELECTION.extend(a, at[1]);
		return true;
	}
	SELECTION.collapse(a, at[1]);
	if (n === 2 && a.nodeType === 3) {
		const s = a.data;
		let b = at[1], e = b;
		while (b > 0 && WORDCH.test(s[b - 1]))
			b--;
		while (e < s.length && WORDCH.test(s[e]))
			e++;
		SELECTION.setBaseAndExtent(a, b, a, e);
	} else if (n > 2) {
		const l = places(blockof(at[0]) || i);
		if (l.length)
			SELECTION.setBaseAndExtent(wrap(l[0][0]), l[0][1], wrap(l[l.length - 1][0]), l[l.length - 1][1]);
	}
	return true;
}
