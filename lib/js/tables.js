// tables.js - a table's rows, sections and cells (HTML 4.9): part of
// dom.js, read in its function, after the tables' own classes.

const ishtml = (i, ...names) => N.ns(i) === 0 && names.includes(N.name(i));
const kidsof = (i, ...names) => N.children(i, true).filter((c) => ishtml(c, ...names));
const making = (name) => document.createElement(name);
const props = (C, o) => {
	for (const k of Object.keys(o))
		defineProperty(C.prototype, k, {...Object.getOwnPropertyDescriptor(o, k), enumerable: true, configurable: true});
};
const nosuchrow = (what, k) => domerr('IndexSizeError', `The index provided (${k}) is not that of a ${what}.`);

// its rows as they count: its head's, its own and its bodies', its foot's
function tablerows(t) {
	const h = [], b = [], f = [];
	for (const c of N.children(t, true))
		if (ishtml(c, 'tr'))
			b.push(c);
		else if (ishtml(c, 'thead'))
			h.push(...kidsof(c, 'tr'));
		else if (ishtml(c, 'tbody'))
			b.push(...kidsof(c, 'tr'));
		else if (ishtml(c, 'tfoot'))
			f.push(...kidsof(c, 'tr'));
	return [...h, ...b, ...f];
}

// a part there is one of: read, replaced and removed
const only = (el, name) => wrap(kidsof(idof(el), name)[0] || 0);
function putpart(t, name, v) {
	if (v !== null && !(v instanceof HTMLElement))
		throw new TypeError(`Failed to set the property on 'HTMLTableElement': the value is not of the right type.`);
	if (v !== null && name !== 'caption' && N.name(idof(v)) !== name)
		throw domerr('HierarchyRequestError', `Not a ${name} element.`);
	const old = only(t, name);
	if (old)
		old.remove();
	if (v === null)
		return;
	if (name === 'caption')
		t.insertBefore(v, t.firstChild);
	else if (name === 'tfoot')
		t.appendChild(v);
	else
		t.insertBefore(v, wrap(N.children(idof(t), true).find((c) => !ishtml(c, 'caption', 'colgroup')) || 0));
}
function makepart(t, name) {
	let e = only(t, name);
	if (!e)
		putpart(t, name, e = making(name));
	return e;
}

props(G.HTMLTableElement, {
	get caption() { return only(this, 'caption'); },
	set caption(v) { if (v !== null && v !== undefined && !(v instanceof G.HTMLTableCaptionElement)) throw new TypeError("Failed to set the 'caption' property on 'HTMLTableElement': parameter 1 is not of type 'HTMLTableCaptionElement'."); putpart(this, 'caption', v ?? null); },
	get tHead() { return only(this, 'thead'); },
	set tHead(v) { if (v !== null && v !== undefined && !(v instanceof G.HTMLTableSectionElement)) throw new TypeError("Failed to set the 'tHead' property on 'HTMLTableElement': parameter 1 is not of type 'HTMLTableSectionElement'."); putpart(this, 'thead', v ?? null); },
	get tFoot() { return only(this, 'tfoot'); },
	set tFoot(v) { if (v !== null && v !== undefined && !(v instanceof G.HTMLTableSectionElement)) throw new TypeError("Failed to set the 'tFoot' property on 'HTMLTableElement': parameter 1 is not of type 'HTMLTableSectionElement'."); putpart(this, 'tfoot', v ?? null); },
	get rows() { return live(this, 'rows', () => tablerows(idof(this))); },
	get tBodies() { return live(this, 'tBodies', () => kidsof(idof(this), 'tbody')); },
	createCaption() { return makepart(this, 'caption'); },
	createTHead() { return makepart(this, 'thead'); },
	createTFoot() { return makepart(this, 'tfoot'); },
	deleteCaption() { const e = only(this, 'caption'); if (e) e.remove(); },
	deleteTHead() { const e = only(this, 'thead'); if (e) e.remove(); },
	deleteTFoot() { const e = only(this, 'tfoot'); if (e) e.remove(); },
	createTBody() {
		const b = kidsof(idof(this), 'tbody'), e = making('tbody'), last = b.length ? wrap(b[b.length - 1]) : null;
		this.insertBefore(e, last ? last.nextSibling : null);
		return e;
	},
	insertRow(k = -1) {
		k |= 0;
		const rows = tablerows(idof(this));
		if (k < -1 || k > rows.length)
			throw nosuchrow('row', k);
		const r = making('tr');
		if (!rows.length) {
			const b = kidsof(idof(this), 'tbody');
			(b.length ? wrap(b[b.length - 1]) : this.appendChild(making('tbody'))).appendChild(r);
		} else if (k === -1 || k === rows.length)
			wrap(N.parent(rows[rows.length - 1])).appendChild(r);
		else
			wrap(N.parent(rows[k])).insertBefore(r, wrap(rows[k]));
		return r;
	},
	deleteRow(k) {
		arity('deleteRow', arguments, 1);
		k |= 0;
		const rows = tablerows(idof(this));
		if (k < -1 || k >= rows.length)
			throw nosuchrow('row', k);
		if (rows.length)
			wrap(rows[k === -1 ? rows.length - 1 : k]).remove();
	},
});

// rows of a section, cells of a row: put in and taken out by place
function putrow(el, list, tag, k) {
	k |= 0;
	if (k < -1 || k > list.length)
		throw nosuchrow(tag === 'tr' ? 'row' : 'cell', k);
	return el.insertBefore(making(tag), wrap(k === -1 ? 0 : list[k] || 0));
}
function takerow(list, what, k) {
	k |= 0;
	if (k < -1 || k >= list.length)
		throw nosuchrow(what, k);
	if (list.length)
		wrap(list[k === -1 ? list.length - 1 : k]).remove();
}
props(G.HTMLTableSectionElement, {
	get rows() { return live(this, 'rows', () => kidsof(idof(this), 'tr')); },
	insertRow(k = -1) { return putrow(this, kidsof(idof(this), 'tr'), 'tr', k); },
	deleteRow(k) { arity('deleteRow', arguments, 1); takerow(kidsof(idof(this), 'tr'), 'row', k); },
});
props(G.HTMLTableRowElement, {
	get rowIndex() {
		let p = N.parent(idof(this));
		if (p && ishtml(p, 'thead', 'tbody', 'tfoot'))
			p = N.parent(p);
		return p && ishtml(p, 'table') ? tablerows(p).indexOf(idof(this)) : -1;
	},
	get sectionRowIndex() {
		const p = N.parent(idof(this));
		return p && ishtml(p, 'thead', 'tbody', 'tfoot', 'table') ? kidsof(p, 'tr').indexOf(idof(this)) : -1;
	},
	get cells() { return live(this, 'cells', () => kidsof(idof(this), 'td', 'th')); },
	insertCell(k = -1) { return putrow(this, kidsof(idof(this), 'td', 'th'), 'td', k); },
	deleteCell(k) { arity('deleteCell', arguments, 1); takerow(kidsof(idof(this), 'td', 'th'), 'cell', k); },
});
props(G.HTMLTableCellElement, {
	get cellIndex() {
		const p = N.parent(idof(this));
		return p && ishtml(p, 'tr') ? kidsof(p, 'td', 'th').indexOf(idof(this)) : -1;
	},
});
