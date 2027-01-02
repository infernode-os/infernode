// popover.js: the top layer's elements a page's scripts open and close
// (part of dom.js, put where it has this file's name): popovers (HTML
// §6.12), dialogs (§4.11.4), what a button with popovertarget or
// commandfor does to them (§4.10.6), and the click outside or Escape
// that closes them.

class ToggleEvent extends Event {
	constructor(type, o = {}) {
		if (arguments.length === 0)
			throw new TypeError("Failed to construct 'ToggleEvent': 1 argument required, but only 0 present.");
		o = o || {};
		super(type, o);
		if (o.source !== undefined && o.source !== null && !(o.source instanceof Element))
			throw new TypeError("Failed to construct 'ToggleEvent': member source is not of type Element.");
		hidden(this, {_old: o.oldState === undefined ? '' : str(o.oldState), _new: o.newState === undefined ? '' : str(o.newState), _source: o.source || null});
	}
	get oldState() { return this._old; }
	get newState() { return this._new; }
	get source() { return sourcefor(this); }
}
class CommandEvent extends Event {
	constructor(type, o = {}) {
		if (arguments.length === 0)
			throw new TypeError("Failed to construct 'CommandEvent': 1 argument required, but only 0 present.");
		o = o || {};
		super(type, o);
		if (o.source !== undefined && o.source !== null && !(o.source instanceof Element))
			throw new TypeError("Failed to construct 'CommandEvent': member source is not of type Element.");
		hidden(this, {_command: o.command === undefined ? '' : str(o.command), _source: o.source || null});
	}
	get command() { return this._command; }
	get source() { return sourcefor(this); }
}
// an event's source, as what is listening may see it
function sourcefor(ev) {
	return ev._source && ev.currentTarget ? retarget(ev._source, ev.currentTarget) : ev._source;
}
strict(ToggleEvent, 1), strict(CommandEvent, 1);
Object.assign(G, {ToggleEvent, CommandEvent});

const POPS = new Map();	// element -> {mode, busy, before, invoker, toggled, above: the open popover it was opened from}
const AUTOS = [], HINTS = [];	// those open that close one another, the first opened first
const DIALOGS = [];	// open dialogs, likewise

function popof(i) {
	let p = POPS.get(i);
	if (!p)
		POPS.set(i, p = {mode: null, busy: false, before: 0, invoker: 0, toggled: null, above: 0});
	return p;
}
const popshowing = (i) => N.attr(i, '\u0000popover-open') !== null;
const popkind = (i) => N.ns(i) === 0 ? wrap(i).popover : null;	// auto, hint, manual or null
const ismodal = (i) => N.attr(i, '\u0000modal') !== null;

// what an element is in, as it is shown: its slot, its shadow root's host
function flatup(i) {
	const p = N.parent(i);
	if (!p)
		return 0;
	if (W[p] && W[p]._host)
		return idof(W[p]._host);
	const h = W[p] && W[p]._shadowroot;
	if (h) {
		const s = assignedslot(i, h);
		if (s)
			return idof(s);
	}
	return N.kind(p) === ELEMENT ? p : 0;
}
function flatin(i, anc) {	// i is anc or in it
	for (; i; i = flatup(i))
		if (i === anc)
			return true;
	return false;
}

// a toggle event a task from now; one still to come is told in this one
function toggletask(i, was, now, source, of = 'toggled') {	// (of: a dialog that is a popover too has a task for each)
	const p = popof(i);
	if (p[of]) {
		was = p[of].was;
		p[of].off = true;
	}
	const t = p[of] = {was, off: false};
	settimer(() => {
		if (t.off)
			return;
		p[of] = null;
		fire(wrap(i), 'toggle', {oldState: was, newState: now, source}, ToggleEvent);
	}, 0, [], false);
}

// whether i can now be shown, or hidden (HTML's check popover validity)
function popvalid(i, showing, loud, gone, doc = null) {	// (doc: the document it was in)
	if (popkind(i) === null) {
		if (loud)
			throw domerr('NotSupportedError', 'The element does not have a popover attribute, or its value is not one.');
		return gone && popshowing(i);
	}
	if (popshowing(i) !== showing)
		return false;
	if (doc && docof(i) !== doc && !gone) {
		if (loud)
			throw domerr('InvalidStateError', 'The element has been moved to another document.');
		return false;
	}
	if (gone || showing && hasframed && asleep(wrap(i)))	// (one whose page has gone can be hidden still)
		return true;
	if (!showing && poptelling && popkind(i) !== 'manual') {	// (none opens while another is being told it opens or closes)
		if (loud)
			throw domerr('InvalidStateError', 'Another popover is being shown or hidden.');
		return false;
	}
	if (!indocument(i) || N.name(i) === 'dialog' && ismodal(i) || FULLSCREENS.includes(wrap(i))) {
		if (loud)
			throw domerr('InvalidStateError', !indocument(i) ? 'The element is not in a document.' : 'The element is a modal dialog, or is fullscreen.');
		return false;
	}
	return true;
}

let poptelling = 0;	// beforetoggle is being told of one that closes others
function poptell(i, init) {
	const k = popkind(i) === 'manual' ? 0 : 1;
	poptelling += k;
	try { return fire(wrap(i), 'beforetoggle', init, ToggleEvent); } finally { poptelling -= k; }
}
function showpopover(i, loud, source) {
	const doc = docof(i);
	if (!popvalid(i, false, loud, false, doc))
		return;
	const p = popof(i), nested = p.busy, el = wrap(i);
	p.busy = true;
	try {
		if (!poptell(i, {cancelable: true, oldState: 'closed', newState: 'open', source}) ||
		    !popvalid(i, false, loud, false, doc))
			return;
		const kind = popkind(i), src = source ? idof(source) : 0;
		let restore = false, mode = kind;
		p.above = 0;
		if (kind === 'auto')
			pickersout(i);
		if (kind !== 'manual') {
			// a hint closes the hints it was not opened from and leaves
			// the autos alone; an auto closes the hints, and the autos
			// it was not opened from; one opened from a hint goes as one
			const over = popabove(i, AUTOS, src), hint = popabove(i, HINTS, src);
			if (hint)
				mode = 'hint';
			hidestack(HINTS, hint, restore, !nested);
			if (mode === 'auto')
				hidestack(AUTOS, over, restore, !nested);
			const list = mode === 'auto' ? AUTOS : HINTS;
			p.above = hint || over;
			if (popkind(i) !== kind) {
				if (loud)
					throw domerr('InvalidStateError', 'The value of the popover attribute was changed while the popover was being opened.');
				return;
			}
			if (!popvalid(i, false, loud, false, doc))
				return;
			restore = AUTOS.length + HINTS.length === 0;
			list.push(i);
		}
		p.mode = mode;
		p.before = 0;
		p.invoker = src;
		const was = focused;
		if (src)	// its implicit anchor
			N.setattr(i, '\u0000popover-from', String(src));
		else
			N.delattr(i, '\u0000popover-from');
		N.setattr(i, '\u0000popover-open', String(++toplayers));
		if (N.name(i) === 'dialog')
			dialogfocus(i);
		else {
			const f = N.attr(i, 'autofocus') !== null ? delegate(i) || i : autofocusin(i, true);
			if (f)
				focuson(f);
		}
		if (restore && popkind(i) !== null)
			p.before = was;
		toggletask(i, 'closed', 'open', source || null);
	} finally {
		if (!nested)
			p.busy = false;
	}
}

// gone: it has left the document, or its attribute has changed
function hidepopover(i, refocus, events, loud, source, gone) {
	const doc = docof(i);
	if (!popvalid(i, true, loud, gone, doc))
		return;
	const p = popof(i), nested = p.busy, el = wrap(i);
	if (nested)
		events = false;
	p.busy = true;
	try {
		if (p.mode === 'auto' || p.mode === 'hint') {
			hideafter(i, refocus, events);
			if (!popvalid(i, true, loud, gone, doc))
				return;
		}
		const last = AUTOS[AUTOS.length-1] === i;
		if (events) {
			poptell(i, {oldState: 'open', newState: 'closed', source: source || null});
			if (last && AUTOS[AUTOS.length-1] !== i)
				hideafter(i, refocus, false);
			if (!popvalid(i, true, loud, gone, doc))
				return;
		}
		interesthidden(i, events);
		if (!popshowing(i))
			return;
		for (const l of [AUTOS, HINTS])
			if (l.includes(i))
				l.splice(l.indexOf(i), 1);
		p.mode = null;
		p.above = 0;
		p.invoker = 0;
		N.delattr(i, '\u0000popover-open');
		if (events)
			toggletask(i, 'open', 'closed', source || null);
		const back = p.before;
		p.before = 0;
		if (back && refocus && (!focused || flatin(focused, i)) && indocument(back) && !flatin(back, i)) {
			quietfocus = true;
			try { wrap(back).focus({preventScroll: true}); } finally { quietfocus = false; }
		}
		else if (focused && flatin(focused, i) && !shownbox(focused))	// (what is no longer rendered has it no longer)
			wrap(focused).blur();
	} finally {
		if (!nested)
			p.busy = false;
	}
}

// those opened after end, or all of them for 0
function hidestack(list, end, refocus, events) {
	for (let again = true, n = 0; again && n < 100; n++) {
		const k = list.indexOf(end);
		if (end && k < 0 || k + 1 >= list.length)
			return;
		const to = list[k + 1];
		for (let m = 0; popshowing(to) && list.length && m < 1000; m++)
			hidepopover(list[list.length-1], refocus, events, false, null, true);
		again = end && list.includes(end) && list[list.length-1] !== end;
		if (again)
			events = false;
	}
}
// those opened from i, which is to go
function hideafter(i, refocus, events) {
	if (HINTS.includes(i)) {
		hidestack(HINTS, i, refocus, events);
		return;
	}
	const k = HINTS.findIndex((h) => openedfrom(h, i));
	if (k >= 0)
		hidestack(HINTS, k ? HINTS[k-1] : 0, refocus, events);
	hidestack(AUTOS, i, refocus, events);
}
function openedfrom(h, i) {
	for (let n = 0; h && n < 1000; n++)
		if ((h = popof(h).above) === i)
			return true;
	return false;
}
// all but end and those it was opened from; 0: all
function hideuntil(end, refocus, events) {
	if (end && HINTS.includes(end)) {
		hidestack(HINTS, end, refocus, events);
		let a = end;
		while (a && !AUTOS.includes(a))
			a = popof(a).above;
		hidestack(AUTOS, a, refocus, events);
	} else {
		hidestack(HINTS, 0, refocus, events);
		hidestack(AUTOS, end, refocus, events);
	}
}

function openpopat(i) {	// the open popover i is, or is in
	for (; i; i = flatup(i))
		if (N.kind(i) === ELEMENT && popshowing(i) && (popof(i).mode === 'auto' || popof(i).mode === 'hint'))
			return i;
	return 0;
}
// the open popover of list that i's opening is to leave open: the one it
// is in, or its source is
function popabove(i, list, source) {
	let best = -1;
	const look = (c) => {
		while (c) {
			const a = openpopat(c);
			if (!a)
				return;
			if (list.includes(a)) {
				best = Math.max(best, list.indexOf(a));
				return;
			}
			c = flatup(a);
		}
	};
	look(flatup(i));
	look(source);
	return best < 0 ? 0 : list[best];
}

// ---- focus in what is opened ----

let anyfocus = 0;	// one focus() is let focus though it cannot be (a dialog)
function focuson(i) {
	anyfocus = i;
	try { wrap(i).focus(); } finally { anyfocus = 0; }
}
function shownbox(i) { return !(cvskips(i) & 1) && N.box(i)[0] || N.attr(i, 'tabindex') !== null && N.computed(i, 'display') !== 'none'; }
// whether i is rendered, as what is to have the focus must be (HTML
// 6.6.2), or stands for what is: an area of a picture's map, and what is
// in a canvas
function renders(i) {
	if (N.computed(i, 'visibility') !== 'visible' || cvskips(i) & 1)
		return false;
	if (N.box(i)[0])
		return true;
	if (N.name(i) === 'area' && N.ns(i) === 0) {
		let m = N.parent(i);
		while (m && !(N.kind(m) === ELEMENT && N.name(m) === 'map'))
			m = N.parent(m);
		const nm = m && N.kind(m) === ELEMENT ? [N.attr(m, 'name'), N.attr(m, 'id')].filter((v) => v).map((v) => '#' + v) : [];
		return N.descendants(showndoc(i), 'name', 'img').some((g) => nm.includes(N.attr(g, 'usemap')) && N.box(g)[0]);
	}
	for (let p = i; p; p = flatup(p))
		if (N.kind(p) === ELEMENT) {
			if (p !== i && N.name(p) === 'canvas' && N.ns(p) === 0)
				return true;
			if (N.computed(p, 'display') === 'none')
				return false;
		}
	return N.ns(i) === 1 || /^(audio|video)$/.test(N.name(i)) || N.computed(i, 'display') === 'contents' || N.attr(i, 'tabindex') !== null && N.name(i) !== 'option';
}
function eachin(i, f, light) {	// the first within i, what delegates' shadow trees too (light: not i's own)
	const r = !light && W[i] && W[i]._shadowroot;
	for (const c of N.children(r && r._delegates ? idof(r) : i, true)) {
		const a = f(c) || (N.name(c) !== 'dialog' || N.attr(c, 'open') !== null ? eachin(c, f) : 0);
		if (a)
			return a;
	}
	return 0;
}
function autofocusin(i, light) {
	return eachin(i, (c) => N.attr(c, 'autofocus') !== null && (canfocus(c) || delegate(c)) && shownbox(c) ? (delegate(c) || c) : 0, light);
}
function delegate(i) {	// what a host with delegatesFocus gives it to
	const r = W[i] && W[i]._shadowroot;
	return r && r._delegates ? autofocusin(i) || eachin(i, (c) => canfocus(c) && shownbox(c) ? c : 0) : 0;
}
function dialogfocus(i) {
	if (inertat(i)) {	// (nothing in it can be focused; what is outside a modal one is inert too)
		if (ismodal(i) && document.activeElement)
			document.activeElement.blur();
		return;
	}
	const f = N.attr(i, 'autofocus') !== null ? i :
		autofocusin(i) || eachin(i, (c) => canfocus(c) && shownbox(c) && !inertat(c) ? delegate(c) || c : 0) || i;
	focuson(f);
}
function inertat(i) {
	const at = DIALOGS.length && hasframed ? framedoc(i) : 0;	// (its own document's alone)
	const top = DIALOGS.length ? DIALOGS.filter((d) => ismodal(d) && indocument(d) && (!hasframed || framedoc(d) === at)).pop() : 0;
	if (top && !flatin(i, top))	// (what a modal dialog blocks: HTML 6.3.2)
		return true;
	while (i && N.kind(i) !== ELEMENT)
		i = flatup(i);
	const how = i ? N.computed(i, 'interactivity') : '';	// (what the inert attribute is by the browser's sheet)
	if (how)
		return how === 'inert';
	for (; i; i = flatup(i))
		if (N.kind(i) === ELEMENT && N.attr(i, 'inert') !== null)
			return true;
	return false;
}

// ---- dialogs ----

defineProperty(G.HTMLDialogElement.prototype, 'returnValue', {
	get() { return this._returns === undefined ? '' : this._returns; },
	set(v) { hidden(this, {_returns: str(v)}); }, enumerable: true, configurable: true});
defineProperty(G.HTMLDialogElement.prototype, 'closedBy', {
	get() { return closedby(idof(this)); },
	set(v) { setattr(idof(this), 'closedby', str(v)); }, enumerable: true, configurable: true});
function closedby(i) {
	const v = lowascii(N.attr(i, 'closedby') || '');
	return v === 'any' || v === 'closerequest' || v === 'none' ? v : ismodal(i) ? 'closerequest' : 'none';
}
function opendialog(d, modal, source) {
	const i = idof(d), what = "Failed to execute '" + (modal ? 'showModal' : 'show') + "' on 'HTMLDialogElement': ";
	if (d.open) {
		if (ismodal(i) === modal)
			return;
		throw domerr('InvalidStateError', what + "The element already has an 'open' attribute, and therefore cannot be opened " + (modal ? 'modally.' : 'non-modally.'));
	}
	if (modal && !d.isConnected)
		throw domerr('InvalidStateError', what + 'The element is not in a Document.');
	if (modal && popshowing(i))
		throw domerr('InvalidStateError', what + 'The dialog is already open as a Popover, and therefore cannot be opened modally.');
	if (!fire(d, 'beforetoggle', {cancelable: true, oldState: 'closed', newState: 'open', source}, ToggleEvent) || d.open)
		return;
	if (modal && (!d.isConnected || popshowing(i)))
		return;
	pickersout(i);
	toggletask(i, 'closed', 'open', source || null, 'opened');
	popof(i).before = focused;
	if (modal)
		N.setattr(i, '\u0000modal', String(++toplayers));	// layout, :modal and the top layer read it
	d.open = true;
	hideuntil(popabove(i, HINTS, 0) || popabove(i, AUTOS, 0), false, true);
	if (d.isConnected)
		dialogfocus(i);
}
function closedialog(d, v, source) {
	const i = idof(d);
	if (!d.open)
		return;
	fire(d, 'beforetoggle', {oldState: 'open', newState: 'closed', source: source || null}, ToggleEvent);
	if (!d.open)
		return;
	toggletask(i, 'open', 'closed', source || null, 'opened');
	const was = ismodal(i);
	N.delattr(i, '\u0000modal');
	d.open = false;
	if (v !== undefined && v !== null)
		d.returnValue = v;
	const back = popof(i).before;
	popof(i).before = 0;
	if (back && indocument(back) && (was || focused && flatin(focused, i)))
		wrap(back).focus({preventScroll: true});
	else if (focused && flatin(focused, i))
		wrap(focused).blur();
	settimer(() => fire(d, 'close', {}), 0, [], false);
}
function requestclose(d, v, source) {
	if (d.open && fire(d, 'cancel', {cancelable: true}))
		closedialog(d, v, source);
}
shownin(G.HTMLDialogElement.prototype, {
	show() { opendialog(this, false, null); },
	showModal() { opendialog(this, true, null); },
	close(v) { closedialog(this, v === undefined ? undefined : str(v), null); },
	requestClose(v) {
		if (!this.isConnected)
			return;
		requestclose(this, v === undefined ? undefined : str(v), null);
	},
});
function dialogchanged(i, open) {	// its open attribute set or taken away
	const k = DIALOGS.indexOf(i);
	if (open && k < 0)
		DIALOGS.push(i);
	else if (!open && k >= 0)
		DIALOGS.splice(k, 1);
}

// ---- buttons that work them ----

// attributes that name an element, set as one (HTML §2.6.1): it is
// what is meant until the attribute is set, and while it can be seen
// from there
const NAMED = new Map();	// element -> {attribute: [elements]}
const ELEMENTATTRS = {popoverTargetElement: 'popovertarget', commandForElement: 'commandfor', interestForElement: 'interestfor', ariaActiveDescendantElement: 'aria-activedescendant'};
const ELEMENTLISTS = {ariaActionsElements: 'aria-actions', ariaControlsElements: 'aria-controls', ariaDescribedByElements: 'aria-describedby', ariaDetailsElements: 'aria-details',
	ariaErrorMessageElements: 'aria-errormessage', ariaFlowToElements: 'aria-flowto', ariaLabelledByElements: 'aria-labelledby', ariaOwnsElements: 'aria-owns'};
const NAMING = new Set([...Object.values(ELEMENTATTRS), ...Object.values(ELEMENTLISTS)]);
function unnamed(i, attr) {	// the attribute was changed otherwise
	const n = NAMED.get(i);
	if (n && !n.setting && n[attr] && (attr !== 'aria-actions' || N.attr(i, attr) !== null)) {	// (whose elements outlive it: ARIA 1.3)
		delete n[attr];
		N.delattr(i, '\0els ' + attr);
	}
}
function setnamed(i, attr, els) {
	let n = NAMED.get(i);
	if (els === null) {
		if (n) {
			delete n[attr];
			N.delattr(i, '\0els ' + attr);
		}
		delattr(i, attr);
		return;
	}
	if (!n)
		NAMED.set(i, n = {});
	hidden(n, {setting: true});
	try { setattr(i, attr, ''); } finally { n.setting = false; }
	n[attr] = els.map(idof);
	N.setattr(i, '\0els ' + attr, n[attr].join(' '));	// (for aria.b)
}
function seenfrom(i, e) {	// e is in i's tree, or one its hosts are in
	const r = rootof(e);
	for (let q = rootof(i); ; q = rootof(idof(W[q]._host))) {
		if (q === r)
			return true;
		if (!W[q] || !W[q]._host)
			return false;
	}
}
function namedby(i, attr) {	// the elements, or null if it has not the attribute
	const n = NAMED.get(i);
	if (n && n[attr])
		return n[attr].filter((e) => seenfrom(i, e));
	const v = N.attr(i, attr);
	if (v === null)
		return null;
	const root = rootof(i), r = [];
	for (const id of attr === 'popovertarget' || attr === 'commandfor' || attr === 'interestfor' || attr === 'aria-activedescendant' ? [v] : v.split(/[ \t\n\f\r]+/)) {
		const e = id && N.descendants(root, 'name', '*').find((e) => N.attr(e, 'id') === id);
		if (e)
			r.push(e);
	}
	return r;
}
function namedattr(C, prop, attr) {
	defineProperty(C.prototype, prop, {
		get: getter(prop, function () { const l = namedby(idof(this), attr); return l && l.length ? wrap(l[0]) : null; }).get,
		set: Object.getOwnPropertyDescriptor({set [prop](v) {
			if (v !== null && v !== undefined && !(v instanceof Element))
				throw new TypeError("Failed to set the '" + prop + "' property: the value is not of type 'Element'.");
			setnamed(idof(this), attr, v ? [v] : null);
		}}, prop).set, enumerable: true, configurable: true});
}
for (const C of [HTMLButtonElement, HTMLInputElement])
	namedattr(C, 'popoverTargetElement', 'popovertarget');
namedattr(HTMLButtonElement, 'commandForElement', 'commandfor');
namedattr(Element, 'ariaActiveDescendantElement', 'aria-activedescendant');
for (const prop in ELEMENTLISTS) {
	const attr = ELEMENTLISTS[prop], last = new WeakMap();
	defineProperty(Element.prototype, prop, {
		get() {	// (the same array while it says the same)
			const l = namedby(idof(this), attr);
			if (l === null)
				return null;
			const was = last.get(this);
			if (was && was.length === l.length && was.every((e, k) => idof(e) === l[k]))
				return was;
			const r = Object.freeze(l.map(wrap));
			last.set(this, r);
			return r;
		},
		set(v) {
			if (v === null || v === undefined) {
				setnamed(idof(this), attr, null);
				return;
			}
			v = [...v];
			if (!v.every((e) => e instanceof Element))
				throw new TypeError("Failed to set the '" + prop + "' property: a value is not of type 'Element'.");
			setnamed(idof(this), attr, v);
		}, enumerable: true, configurable: true});
}

const COMMANDS = new Set(['toggle-popover', 'show-popover', 'hide-popover', 'close', 'request-close', 'show-modal']);
defineProperty(HTMLButtonElement.prototype, 'command', {
	get() {
		const v = N.attr(idof(this), 'command') || '';
		return v.startsWith('--') ? v : COMMANDS.has(lowascii(v)) ? lowascii(v) : '';
	},
	set(v) { setattr(idof(this), 'command', str(v)); }, enumerable: true, configurable: true});
// submit, reset or button: with none of them it submits, but for one that
// commands something
function buttontype(i) {
	const t = lowascii(N.attr(i, 'type') || '');
	if (t === 'submit' || t === 'reset' || t === 'button')
		return t;
	return N.attr(i, 'command') !== null || N.attr(i, 'commandfor') !== null || N.parent(i) && N.name(N.parent(i)) === 'select' && N.ns(N.parent(i)) === 0 ? 'button' : 'submit';
}
defineProperty(HTMLButtonElement.prototype, 'type', {
	get() { return buttontype(idof(this)); },
	set(v) { setattr(idof(this), 'type', str(v)); }, enumerable: true, configurable: true});

function popovertarget(i) {	// the popover the button i is for
	const w = wrap(i), nm = N.name(i);
	if (N.ns(i) !== 0 || nm !== 'button' && !(nm === 'input' && ['button', 'submit', 'reset', 'image'].includes(w.type)) || w.matches(':disabled'))
		return 0;
	if (w.form && (nm === 'button' ? buttontype(i) === 'submit' : w.type === 'submit' || w.type === 'image'))
		return 0;
	const l = N.attr(i, 'popovertarget') === null ? null : namedby(i, 'popovertarget');
	const t = l && l.length ? reftarget(l[0]) : 0;
	return t && popkind(t) !== null ? t : 0;
}

// what a click on the button i does but submit or reset; false: nothing
function buttonworks(i, target) {
	const w = wrap(i);
	if (N.name(i) === 'button') {
		const l = N.attr(i, 'commandfor') === null ? null : namedby(i, 'commandfor');
		if (l && l.length && reftarget(l[0])) {
			const t = lowascii(N.attr(i, 'type') || '');
			if (w.form && t !== 'button')
				return t !== 'submit' && t !== 'reset';	// (those do that; one that says nothing does nothing)
			docommand(w, wrap(reftarget(l[0])));
			return true;
		}
	}
	const p = popovertarget(i);
	if (!p)
		return false;
	if (target && p !== i && flatin(target, p) && flatin(p, i))
		return true;	// (a click in a popover that is in its own button)
	const act = w.popoverTargetAction, open = popshowing(p);
	if (open && act !== 'show')
		hidepopover(p, true, true, false, w);
	else if (!open && act !== 'hide')
		showpopover(p, false, w);
	return true;
}
function docommand(w, t) {
	const c = w.command, i = idof(t), dialog = N.ns(i) === 0 && N.name(i) === 'dialog';
	if (c === '')
		return;
	if (!c.startsWith('--') && (N.ns(i) !== 0 || !(dialog || c.endsWith('popover'))))
		return;
	if (!fire(t, 'command', {cancelable: true, composed: true, command: c, source: w}, CommandEvent) || !t.isConnected)
		return;
	const open = popshowing(i);
	switch (c) {
	case 'toggle-popover': case 'show-popover': case 'hide-popover':
		if (popkind(i) === null)
			return;
		if (open && c !== 'show-popover')
			hidepopover(i, true, true, false, w);
		else if (!open && c !== 'hide-popover')
			showpopover(i, false, w);
		return;
	case 'show-modal':
		if (!t.open && !open)
			opendialog(t, true, w);
		return;
	case 'close': case 'request-close': {
		const v = N.attr(idof(w), 'value');
		if (t.open)
			(c === 'close' ? closedialog : requestclose)(t, v === null ? undefined : v, w);
	}
	}
}

// ---- closing by a click outside, or Escape ----

let pressedpop = 0, presseddialog = 0;
function clickedpop(i) {	// the topmost open popover a click on i is for
	let by = 0;
	for (let p = i; p && !by; p = flatup(p))
		if (N.kind(p) === ELEMENT && (N.name(p) === 'button' || N.name(p) === 'input')) {
			const w = wrap(p);
			const t = popovertarget(p) || N.name(p) === 'button' && N.attr(p, 'commandfor') !== null &&
				w.command.endsWith('-popover') && !w.command.startsWith('--') &&
				!(w.form && lowascii(N.attr(p, 'type') || '') !== 'button') && reftarget((namedby(p, 'commandfor') || [])[0] || 0);
			if (t && popshowing(t) && popof(t).mode !== 'manual')
				by = t;
		}
	const at = openpopat(i), pos = (p) => p ? HINTS.includes(p) ? AUTOS.length + HINTS.indexOf(p) : AUTOS.indexOf(p) : -1;
	return pos(at) >= pos(by) ? at : by;
}
function clickeddialog(i, x, y) {
	if (N.name(i) === 'dialog' && ismodal(i)) {	// (its backdrop is it too)
		const r = wrap(i).getBoundingClientRect();
		if (x < r.left || x >= r.right || y < r.top || y >= r.bottom)
			return 0;
	}
	for (let p = i; p; p = flatup(p))
		if (N.kind(p) === ELEMENT && N.name(p) === 'dialog' && N.attr(p, 'open') !== null)
			return p;
	return 0;
}
function pressed(i, x, y) {
	if (AUTOS.length + HINTS.length)
		pressedpop = clickedpop(i);
	if (DIALOGS.length)
		presseddialog = clickeddialog(i, x, y);
}
function released(i, x, y) {
	if (AUTOS.length + HINTS.length) {
		const at = clickedpop(i);
		if (at === pressedpop)
			hideuntil(at, false, true);
	}
	pressedpop = 0;
	const top = DIALOGS.filter(connected).pop();
	if (top && closedby(top) === 'any') {
		const at = clickeddialog(i, x, y);
		if (at === presseddialog && at !== top)
			requestclose(wrap(top));
	}
	presseddialog = 0;
}
// CloseWatcher (HTML 6.3.4): what a script would have Escape close, in
// groups: a person's use of the page lets one more group be, and those
// made with none between are closed together
const WATCHERS = [];	// [{at: its place among what is on top, l: its watchers}]
let watchgroups = 1, watchmore = true;
function watchused() {	// the person has used the page
	if (watchmore)
		watchgroups++;
	watchmore = false;
}
function watchersclose() {
	const g = WATCHERS[WATCHERS.length - 1];
	for (const w of [...g.l].reverse())
		if (!watcherask(w, WATCHERS.length < watchgroups && isactive()))
			break;
	if (watchgroups > 1)
		watchgroups--;
	return true;
}
function watcherask(w, may) {	// whether it went; may: a script may keep it
	if (w._gone || w._asking)
		return true;
	w._asking = true;
	try {
		if (!fire(w, 'cancel', {cancelable: may}) && may) {
			activated = -Infinity;
			return false;
		}
	} finally {
		w._asking = false;
	}
	w.close();
	return true;
}
class CloseWatcher extends EventTarget {
	constructor(o = undefined) {
		if (o !== undefined && o !== null && !isobj(o))
			throw new TypeError("Failed to construct 'CloseWatcher': The provided value is not of type 'CloseWatcherOptions'.");
		const s = o ? o.signal : undefined;
		if (s !== undefined && !(s instanceof AbortSignal))
			throw notof("construct 'CloseWatcher'", 1, 'CloseWatcherOptions');
		super();
		hidden(this, {_gone: false, _asking: false});
		watchmore = true;
		if (s && s.aborted) {
			this._gone = true;
			return;
		}
		if (s)
			s.addEventListener('abort', () => this.destroy(), {once: true});
		if (WATCHERS.length < watchgroups)
			WATCHERS.push({at: ++toplayers, l: [this]});
		else
			WATCHERS[WATCHERS.length - 1].l.push(this);
	}
	requestClose() { watcherask(this, true); }
	close() {
		if (this._gone)
			return;
		this.destroy();
		fire(this, 'close');
	}
	destroy() {
		this._gone = true;
		for (const g of WATCHERS) {
			const k = g.l.indexOf(this);
			if (k >= 0) {
				g.l.splice(k, 1);
				if (!g.l.length)
					WATCHERS.splice(WATCHERS.indexOf(g), 1);
				return;
			}
		}
	}
}
strictops(CloseWatcher);
handlerprops(CloseWatcher.prototype, ['cancel', 'close']);
globals({CloseWatcher});

function escaped() {	// closes the topmost; whether there was one
	const at = (i) => +(N.attr(i, '\u0000popover-open') || N.attr(i, '\u0000modal') || 0);
	const l = [...AUTOS, ...HINTS, ...DIALOGS.filter((i, k) => indocument(i) && (closedby(i) !== 'none' || k === DIALOGS.length - 1))];
	const i = l.length ? l.reduce((a, b) => at(b) >= at(a) ? b : a) : 0;
	if (WATCHERS.length && (!i || WATCHERS[WATCHERS.length - 1].at > at(i)))
		return watchersclose();
	if (!i)
		return false;
	if (!popshowing(i) && closedby(i) === 'none')
		return false;
	if (popshowing(i))
		hidepopover(i, true, true, false, null);
	else
		requestclose(wrap(i));
	return true;
}

// ---- details (HTML 4.11.1) ----

const PARSEDOPEN = [];
const DETAILS = new Set();	// those that have been told of as open or closed
function detailsopen(i, was, now) {	// its open attribute has changed, or it came with it
	DETAILS.add(i);
	if (was !== now)
		toggletask(i, was ? 'open' : 'closed', now ? 'open' : 'closed', null);
	if (now)
		for (const o of detailsgroup(i))
			delattr(o, 'open');
}
function detailsread() {
	for (const i of PARSEDOPEN.splice(0))
		if (!popof(i).toggled && N.attr(i, 'open') !== null)
			toggletask(i, 'closed', 'open', null);
}
function detailsgroup(i) {	// the others of its name in its tree that are open
	const n = N.attr(i, 'name');
	return !n ? [] : N.descendants(rootof(i), 'name', 'details').filter((o) => o !== i && N.ns(o) === 0 && N.attr(o, 'name') === n && N.attr(o, 'open') !== null);
}
function detailsin(i, parsed) {	// it has come into a tree: closed if another of its name is open
	if (N.attr(i, 'open') === null)
		return;
	const shut = detailsgroup(i).some((o) => DETAILS.has(o));
	if (!DETAILS.has(i)) {	// (it came with it: told of once the page has been read)
		DETAILS.add(i);
		parsed ? PARSEDOPEN.push(i) : toggletask(i, 'closed', 'open', null);
	}
	if (shut)
		delattr(i, 'open');
}
// the details whose summary i is, or 0
function summaryfor(i) {
	const p = N.parent(i);
	return N.name(i) === 'summary' && N.ns(i) === 0 && p && N.kind(p) === ELEMENT && N.name(p) === 'details' && N.ns(p) === 0 &&
		N.children(p, false).find((c) => N.kind(c) === ELEMENT && N.name(c) === 'summary' && N.ns(c) === 0) === i ? p : 0;
}
function summaryworks(i) {	// a click on the summary i; whether that did something
	const d = summaryfor(i);
	if (d)
		N.attr(d, 'open') === null ? setattr(d, 'open', '') : delattr(d, 'open');
	return d !== 0;
}
