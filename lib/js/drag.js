// Drag and drop (HTML 6.12), and what holds what is dragged, chosen or
// copied (DataTransfer).  Part of dom.js, put in at its marker.  A drag
// stays in the page it began in.

class FileList {
	constructor(k) {
		if (k !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_l: []});
	}
	get length() { return this._l.length; }
	item(n) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'item' on 'FileList': 1 argument required, but only 0 present.");
		return this._l[n >>> 0] || null;
	}
}
const plainlist = {value: Array.prototype.values, writable: true, configurable: true};
defineProperty(FileList.prototype, Symbol.iterator, plainlist);
function filelist(files) {
	const l = new FileList(KEY);
	setfiles(l, files);
	return l;
}
function setfiles(l, files) {
	for (let k = 0; k < l._l.length; k++)
		delete l[k];
	l._l = files;
	files.forEach((f, k) => defineProperty(l, k, {value: f, enumerable: true, configurable: true}));
}

// ---- the drag data store ----

// what a DataTransfer looks at: its items, how they may be had ('rw',
// 'ro', or 'shut': their kinds alone), and what has been made of them
const dragstore = () => ({items: [], mode: 'rw', gen: 0, types: null, typesgen: -1, objs: null, objsgen: -1});
function dragformat(f) {
	f = lowascii(str(f)).trim();
	return f === 'text' ? 'text/plain' : f === 'url' ? 'text/uri-list' : f;
}
class DataTransferItem {
	constructor(k, store, it) {
		if (k !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_s: store, _it: it});
	}
	get kind() { return this._s.items.includes(this._it) && this._s.mode !== 'gone' ? this._it.kind : ''; }
	get type() { return this._s.items.includes(this._it) && this._s.mode !== 'gone' ? this._it.type : ''; }
	getAsString(f) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'getAsString' on 'DataTransferItem': 1 argument required, but only 0 present.");
		if (f === null || f === undefined)
			return;
		if (typeof f !== 'function')
			throw new TypeError("Failed to execute 'getAsString' on 'DataTransferItem': parameter 1 is not of type 'Function'.");
		const it = this._it;
		if (this.kind === 'string' && this._s.mode !== 'shut')
			queuetask(() => f(it.data));
	}
	getAsFile() { return this.kind === 'file' && this._s.mode !== 'shut' ? this._it.data : null; }
}
class DataTransferItemList {
	constructor(k, store) {
		if (k !== KEY)
			throw new TypeError('Illegal constructor');
		hidden(this, {_s: store, _n: 0});
	}
	get length() { return this._s.mode === 'gone' ? 0 : this._s.items.length; }
	add(data, type) {
		if (arguments.length === 0 || arguments.length === 1 && !(data instanceof File))
			throw new TypeError("Failed to execute 'add' on 'DataTransferItemList': " + (arguments.length ? "parameter 1 is not of type 'File'." : '1 argument required, but only 0 present.'));
		const s = this._s;
		if (s.mode !== 'rw')
			return null;
		let it;
		if (arguments.length === 1)
			it = {kind: 'file', type: data.type, data};
		else {
			const t = lowascii(str(type));
			if (s.items.some((x) => x.kind === 'string' && x.type === t))
				throw domerr('NotSupportedError', "Failed to execute 'add' on 'DataTransferItemList': An item already exists for type '" + t + "'.");
			it = {kind: 'string', type: t, data: str(data)};
		}
		s.items.push(it);
		storechanged(s);
		return this[s.items.length - 1];
	}
	remove(k) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'remove' on 'DataTransferItemList': 1 argument required, but only 0 present.");
		const s = this._s;
		if (s.mode !== 'rw')
			throw domerr('InvalidStateError', "Failed to execute 'remove' on 'DataTransferItemList': The list is not writable.");
		if ((k >>>= 0) >= s.items.length)
			return;
		s.items.splice(k, 1);
		storechanged(s);
	}
	clear() {
		const s = this._s;
		if (s.mode !== 'rw' || !s.items.length)
			return;
		s.items = [];
		storechanged(s);
	}
}
defineProperty(DataTransferItemList.prototype, Symbol.iterator, plainlist);
function storechanged(s) {
	s.gen++;
	storeshown(s);
}
function storeshown(s) {	// its list's indexed properties, and its files
	const l = s.list, items = s.mode === 'gone' ? [] : s.items;
	if (l) {
		for (let k = 0; k < l._n; k++)
			delete l[k];
		l._n = items.length;
		items.forEach((it, k) => defineProperty(l, k, {value: it.obj || (it.obj = new DataTransferItem(KEY, s, it)), enumerable: true, configurable: true}));
	}
	if (s.files)
		setfiles(s.files, s.mode === 'shut' ? [] : items.filter((x) => x.kind === 'file').map((x) => x.data));
}
const DROPEFFECTS = ['none', 'copy', 'link', 'move'];
const EFFECTSALLOWED = ['none', 'copy', 'copyLink', 'copyMove', 'link', 'linkMove', 'move', 'all', 'uninitialized'];
class DataTransfer {
	constructor(k, store) {
		const s = k === KEY ? store : dragstore();
		s.list = new DataTransferItemList(KEY, s);
		s.files = filelist([]);
		hidden(this, {_s: s, _drop: 'none', _allowed: 'none'});
		storeshown(s);
	}
	get dropEffect() { return this._drop; }
	set dropEffect(v) { if (DROPEFFECTS.includes(v = str(v))) this._drop = v; }
	get effectAllowed() { return this._allowed; }
	set effectAllowed(v) { if (EFFECTSALLOWED.includes(v = str(v)) && this._s.mode === 'rw') this._allowed = v; }
	get items() { return this._s.list; }
	get types() {
		const s = this._s;
		if (s.typesgen !== s.gen) {
			s.typesgen = s.gen;
			const l = s.mode === 'gone' ? [] : s.items.filter((x) => x.kind === 'string').map((x) => x.type);
			if (s.mode !== 'gone' && s.items.some((x) => x.kind === 'file'))
				l.push('Files');
			s.types = Object.freeze(l);
		}
		return s.types;
	}
	get files() { return this._s.files; }
	setDragImage(image) {
		if (arguments.length < 3)
			throw new TypeError("Failed to execute 'setDragImage' on 'DataTransfer': 3 arguments required, but only " + arguments.length + ' present.');
		if (!(image instanceof Element))
			throw new TypeError("Failed to execute 'setDragImage' on 'DataTransfer': parameter 1 is not of type 'Element'.");
	}
	getData(format) {
		if (arguments.length === 0)
			throw new TypeError("Failed to execute 'getData' on 'DataTransfer': 1 argument required, but only 0 present.");
		const s = this._s, t = dragformat(format);
		if (s.mode === 'shut' || s.mode === 'gone')
			return '';
		const it = s.items.find((x) => x.kind === 'string' && x.type === t);
		if (!it)
			return '';
		if (lowascii(str(format)).trim() === 'url')	// the first of them (RFC 2483: a # begins a comment)
			return it.data.split(/\r\n|\n|\r/).find((l) => l !== '' && l[0] !== '#') || '';
		return it.data;
	}
	setData(format, data) {
		if (arguments.length < 2)
			throw new TypeError("Failed to execute 'setData' on 'DataTransfer': 2 arguments required, but only " + arguments.length + ' present.');
		const s = this._s, t = dragformat(format);
		data = str(data);
		if (s.mode !== 'rw')
			return;
		const k = s.items.findIndex((x) => x.kind === 'string' && x.type === t);
		if (k >= 0)
			s.items.splice(k, 1);
		s.items.push({kind: 'string', type: t, data});
		storechanged(s);
	}
	clearData(format) {
		const s = this._s;
		if (s.mode !== 'rw')
			return;
		const t = format === undefined ? null : dragformat(format), left = s.items.filter((x) => x.kind === 'file' || t !== null && x.type !== t);
		if (left.length === s.items.length)
			return;
		s.items = left;
		storechanged(s);
	}
}
for (const [n, c] of Object.entries({FileList, DataTransfer, DataTransferItem, DataTransferItemList}))
	defineProperty(c.prototype, Symbol.toStringTag, {value: n, configurable: true});
globals({FileList, DataTransfer, DataTransferItem, DataTransferItemList});

function transferof(name) {
	return (init) => {
		const k = name === 'DragEvent' ? 'dataTransfer' : 'clipboardData', v = init && init[k];
		if (v !== undefined && v !== null && !(v instanceof DataTransfer))
			throw new TypeError("Failed to construct '" + name + "': Failed to read the '" + k + "' property from '" + name + "Init': Failed to convert value to 'DataTransfer'.");
	};
}
const DragEvent = evclass('DragEvent', MouseEvent, {dataTransfer: null}, transferof('DragEvent'));
const ClipboardEvent = evclass('ClipboardEvent', Event, {clipboardData: null}, transferof('ClipboardEvent'));
globals({DragEvent, ClipboardEvent});

// ---- files chosen in an <input type=file> ----

const CHOSEN = new WeakMap();
const chosenfiles = (w) => {
	let l = CHOSEN.get(w);
	if (!l)
		CHOSEN.set(w, l = filelist([]));
	return l;
};
defineProperty(HTMLInputElement.prototype, 'files', {
	get() { return lowertype(idof(this)) === 'file' ? chosenfiles(this) : null; },
	set(v) {
		if (v !== null && v !== undefined && !(v instanceof FileList))
			throw new TypeError("Failed to set the 'files' property on 'HTMLInputElement': Failed to convert value to 'FileList'.");
		if (v && lowertype(idof(this)) === 'file')
			CHOSEN.set(this, v);
	}, enumerable: true, configurable: true});

// ---- dragging ----

let maydrag = null;	// what the pointer went down on that can be dragged: {i, x, y, sel}
let drag = null;	// the drag under way: {source, dt, target, op, from}
function draggableat(i) {	// what a drag begun on i is of
	for (let p = i; p && N.kind(p) === ELEMENT; p = N.parent(p) || hostid(p)) {
		if (N.ns(p) !== 0)
			continue;
		const nm = N.name(p), d = lowascii(N.attr(p, 'draggable') || '');
		if (p === i && (istextfield(p) || nm === 'select') || edithost(i) && p === edithost(i) && d !== 'true')
			return 0;	// (what is pressed there is its text)
		if (d === 'true')
			return p;
		if (d !== 'false' && (nm === 'img' && imgsource(p) || nm === 'a' && N.attr(p, 'href') !== null))
			return p;
	}
	return 0;
}
function hostid(i) {
	const r = W[N.parent(i) || i];
	return r instanceof ShadowRoot ? idof(r._host) : 0;
}
function inselection(x, y) {	// a point of the viewport in the text selected
	if (!SELECTION || SELECTION.isCollapsed || !SELECTION.rangeCount)
		return false;
	for (const r of SELECTION.getRangeAt(0).getClientRects())
		if (x >= r.left && x < r.right && y >= r.top && y < r.bottom)
			return true;
	return false;
}
// the pointer has gone down on i: whether a drag may come of it (then no text is selected)
function dragpress(p, i, x, y) {	// (p: what draggableat gave before the page was told)
	maydrag = null;
	const v = istextfield(i) && focused === i ? rawvalue(i) : '', sel = v && fieldsel(i);
	if (v && sel[0] === 0 && sel[1] === v.length) {	// (all of a field's text)
		maydrag = {i, x, y, sel: true, text: v};
		return true;
	}
	if (p)
		maydrag = {i: p, x, y, sel: false};
	else if (!istextfield(i) && inselection(x, y))
		maydrag = {i, x, y, sel: true};
	return maydrag !== null;
}
function dragevent(i, type, init, opts) {	// true if it is not prevented
	const s = drag.dt._s, mode = type === 'dragstart' ? 'rw' : type === 'drop' ? 'ro' : 'shut';
	const was = s.mode;
	s.mode = mode;
	if (was !== mode)
		storeshown(s);
	try {
		return fire(wrap(i), type, Object.assign({}, init, {cancelable: type !== 'dragleave' && type !== 'dragend', button: 0, relatedTarget: null, dataTransfer: drag.dt}, opts), DragEvent);
	} finally {
		s.mode = 'shut';
		storeshown(s);
	}
}
function effectfor(a, d) {	// what is dropped as, of what the page asks and what is allowed
	if (d === 'none')
		return 'none';
	return a === 'uninitialized' || a === 'all' || lowascii(a).includes(d) ? d : 'none';
}
function effectfirst(a) {	// what it is to begin with
	switch (a) {
	case 'none': return 'none';
	case 'link': case 'linkMove': return 'link';
	case 'move': return 'move';
	case 'uninitialized': return drag.link ? 'link' : 'copy';
	}
	return 'copy';
}
function dragbegin(init) {
	const from = maydrag, s = dragstore(), i = from.i, w = wrap(i);
	maydrag = null;
	if (!connected(i))
		return;
	const nm = N.name(i);
	drag = {source: i, from, dt: new DataTransfer(KEY, s), target: 0, op: 'none', link: nm === 'a' && !from.sel};
	drag.dt._allowed = 'uninitialized';
	const put = (type, data) => s.items.push({kind: 'string', type, data});
	if (from.text)
		put('text/plain', from.text);
	else if (from.sel) {
		put('text/plain', str(SELECTION));
		const d = document.createElement('div');
		d.append(SELECTION.getRangeAt(0).cloneContents());
		put('text/html', d.innerHTML);
	} else if (nm === 'a' || nm === 'img') {
		put('text/uri-list', nm === 'a' ? w.href : w.src);
		if (nm === 'a')
			put('text/plain', w.href);
		put('text/html', w.outerHTML);
	}
	storechanged(s);
	if (!dragevent(i, 'dragstart', Object.assign({}, init, {clientX: from.x, clientY: from.y, x: from.x, y: from.y}))) {
		drag = null;
		return;
	}
	drag.dt._drop = 'none';
	dragging = false;
	const at = over && connected(over) ? over : i;
	fire(wrap(at), 'pointercancel', Object.assign({}, init, {cancelable: false}), PointerEvent);
	fire(wrap(at), 'pointerout', init, PointerEvent);
	for (const e of overchain(at))
		fire(wrap(e), 'pointerleave', Object.assign({}, init, {bubbles: false, cancelable: false}), PointerEvent);
	over = 0;
}
const textdrop = (i) => (istextfield(i) || edithost(i)) && drag.dt._s.items.some((x) => x.kind === 'string' && x.type === 'text/plain');
// the pointer is at x, y, on i: true if it is dragging something
function dragmove(i, init) {
	if (!drag) {
		if (!maydrag || !downat || Math.abs(init.x - maydrag.x) + Math.abs(init.y - maydrag.y) < 4)
			return drag !== null;
		if (maydrag.sel && i && N.computed(i, 'user-select') === 'none')
			return false;
		dragbegin(init);
		if (!drag)
			return false;
		i = i && connected(i) ? i : 0;
	}
	if (connected(drag.source) && !dragevent(drag.source, 'drag', init)) {
		dragdone(false, init);
		return true;
	}
	dragto(i, init);
	return true;
}
function dragto(i, init) {
	[drag.px, drag.py] = [init.pageX, init.pageY];
	const was = drag.target && connected(drag.target) ? drag.target : 0, a = drag.dt._allowed;
	if (i !== drag.target) {
		drag.target = i;
		if (i) {
			drag.dt._drop = effectfirst(a);
			dragevent(i, 'dragenter', init, {relatedTarget: was ? wrap(was) : null});
		}
		if (was) {
			drag.dt._drop = 'none';
			dragevent(was, 'dragleave', init, {relatedTarget: i ? wrap(i) : null});
		}
	}
	if (!i || !connected(i))
		return;
	drag.dt._drop = effectfirst(a);
	if (!dragevent(i, 'dragover', init))
		drag.op = effectfor(a, drag.dt._drop);
	else
		drag.op = textdrop(i) ? effectfor(a, 'copy') : 'none';
}
function dragdone(dropped, init) {
	const d = drag, i = d.target;
	let op = dropped ? d.op : 'none';
	if (i && connected(i))
		if (op === 'none') {
			d.dt._drop = 'none';
			dragevent(i, 'dragleave', init);
		} else {
			d.dt._drop = op;
			if (dragevent(i, 'drop', init) && textdrop(i)) {
				const t = d.dt._s.items.find((x) => x.type === 'text/plain').data;
				if (istextfield(i)) {
					const v = rawvalue(i);
					fieldedit(i, 'insertFromDrop', t, v.length, v.length);
				} else {
					clickcaret(i, init.x, init.y, 1);
					richedit(edithost(i), 'insertFromDrop', t);
				}
			} else
				op = d.dt._drop;
		}
	d.dt._drop = op;
	if (connected(d.source))
		dragevent(d.source, 'dragend', init);
	d.dt._s.mode = 'gone';
	storechanged(d.dt._s);
	drag = null;
}
// the pointer has come up: true if that ended a drag
function dragrelease(i, init) {
	const m = maydrag;
	maydrag = null;
	if (drag) {
		if (i && i !== drag.target)
			dragto(i, init);
		dragdone(true, init);
		return true;
	}
	if (m && m.sel && i)	// (a click in what was selected)
		clickcaret(i, init.x, init.y, 1);
	return false;
}
