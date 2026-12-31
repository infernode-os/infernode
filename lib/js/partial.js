// partial.js - markup put into the page a part at a time (HTML partial
// updates): the setters that take markup as it is and put it beside,
// before or after what is there, those that take it from a stream, and
// <template for=name>, whose contents take the place of the marker of
// that name.  Put into dom.js, after internals.js.
//
// The parser itself (html.b) does the templates whose markers are in the
// same markup; here are those for markers already in the element that is
// streamed into.

// a marker's name, and whether a comment node is one
const markername = (i) => N.kind(i) === COMMENT && (N.name(i) === '?start' || N.name(i) === '?marker') ? wrap(i).getAttribute('name') : null;
function findmarker(top, name) {
	for (let c = N.first(top); c; c = N.next(c)) {
		if (markername(c) === name)
			return c;
		if (N.kind(c) === ELEMENT && !(N.name(c) === 'template' && N.ns(c) === 0)) {
			const m = findmarker(c, name);
			if (m)
				return m;
		}
	}
	return 0;
}
// the templates of frag whose markers are in top already
function patchinto(frag, top) {
	for (const t of select(idof(frag), 'template[for]', true)) {
		const name = N.attr(t, 'for'), m = name ? findmarker(top, name) : 0;
		if (!m)
			continue;
		const into = wrap(N.parent(m)), content = wrap(t).content;
		let end = m, gone = [];
		if (N.name(m) === '?start') {
			let depth = 1;
			end = 0;
			for (let c = N.next(m); c; c = N.next(c)) {
				if (N.kind(c) === COMMENT && N.name(c) === '?start')
					depth++;
				else if (N.kind(c) === COMMENT && N.name(c) === '?end' && --depth === 0) {
					end = c;
					break;
				}
				gone.push(c);
			}
		}
		for (const c of gone)
			if (N.parent(c) === idof(into))
				wrap(c).remove();
		wrap(t).remove();
		into.insertBefore(content, end && N.parent(end) === idof(into) ? wrap(end) : null);
		wrap(m).remove();
		if (end && end !== m)
			wrap(end).remove();
	}
}

