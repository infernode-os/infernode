implement Scrollanchor;

#
# scrollanchor.b - scroll anchoring (CSS Scroll Anchoring 1).  See
# web/scrollanchor.m
#

include "sys.m";
include "draw.m";
	draw: Draw;
	Rect: import draw;
include "outlinefont.m";
include "web/dom.m";
include "web/css.m";
include "web/style.m";
	St, Len: import Style;
include "web/fonts.m";
include "web/layout.m";
	layout: Layout;
	Box, Frag: import layout;
include "web/scrollanchor.m";

init(l: Layout)
{
	layout = l;
}

choice(root: ref Box, vy, vh: int): list of ref Held
{
	if(root == nil)
		return nil;
	r: list of ref Held;
	if(vy > 0 && (h := choose(root, root.y - vy, vh, 0)) != nil)
		r = h :: nil;
	return scrollers(root, r);
}

# those of the scrollers in b that are scrolled
scrollers(b: ref Box, r: list of ref Held): list of ref Held
{
	if(b.node > 0 && b.pse == 0 && b.orth == nil) {
		(nil, sy, cw, ch, nil, nil) := layout->scrollof(b);
		if((cw != 0 || ch != 0) && sy > 0 && (h := choose(b, -b.bt, ch, layout->scrollkey(b))) != nil)
			r = h :: r;
	}
	for(i := 0; i < len b.kids; i++)
		r = scrollers(b.kids[i], r);
	return r;
}

# the anchor of the scroller sc, whose border box is at y in its view
# of height h
choose(sc: ref Box, y, h, key: int): ref Held
{
	if(sc.st == nil || sc.st.noanchor)
		return nil;
	(b, text, at) := examine(sc, y, h);
	if(b == nil)
		return nil;
	n := b.node;
	if(text > 0)
		n = text;
	return ref Held(key, n, at, pathof(b, sc));
}

pathof(b, sc: ref Box): list of (int, ref St)
{
	p: list of (int, ref St);
	for(; b != nil; b = b.parent) {
		if(b.node > 0 && b.pse == 0 && b.st != nil)
			p = (b.node, b.st) :: p;
		if(b == sc)
			break;
	}
	return p;
}

# the first of what is in b, itself at y, that is in view: all of it,
# or the deepest that is in part (2.2)
examine(b: ref Box, y, h: int): (ref Box, int, int)
{
	for(i := 0; i < len b.lines; i++) {
		l := b.lines[i];
		if(y + l.y + l.h <= 0)
			continue;
		if(y + l.y >= h)
			break;
		for(j := 0; j < len l.frags; j++) {
			f := l.frags[j];
			if(f.box != nil && f.box.node > 0 && f.box.pse == 0 && (at := linetop(b, f.box.node)) >= 0)
				return (b, f.box.node, y + at);
		}
	}
	for(i = 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.st == nil || k.st.noanchor || k.pse != 0 || k.st.position == Style->Pfixed || k.st.position == Style->Psticky)
			continue;
		(top, bot) := (y + k.y, y + k.y + k.h);
		if(bot <= 0 && !spills(k) || top >= h)
			continue;
		whole := top >= 0 && bot <= h && k.h > 0;
		if(!whole && k.orth == nil) {
			(d, text, at) := examine(k, top, h);
			if(d != nil)
				return (d, text, at);
		}
		if(k.node > 0 && bot > 0 && k.h > 0)
			return (k, 0, top);
	}
	return (nil, 0, 0);
}

# whether what is in b may show below its box
spills(b: ref Box): int
{
	return b.st.overflowy == Style->Ovisible && len b.kids != 0;
}

# the top in b of the first line that shows any of node n, -1 for none
linetop(b: ref Box, n: int): int
{
	for(i := 0; i < len b.lines; i++) {
		fr := b.lines[i].frags;
		for(j := 0; j < len fr; j++)
			if(fr[j].box != nil && fr[j].box.node == n)
				return b.lines[i].y;
	}
	return -1;
}

moved(root: ref Box, vy: int, h: ref Held): int
{
	sc := root;
	y := root.y - vy;
	if(h.scroller != 0) {
		sc = nil;
		for(l := layout->boxes(root, h.scroller); l != nil; l = tl l)
			if((hd l).pse == 0 && sc == nil)
				sc = hd l;
		if(sc == nil)
			return 0;
		y = -sc.bt;
	}
	(b, at) := find(sc, y, h.node);
	if(b == nil || at == h.at)
		return 0;
	p := pathof(b, sc);
	q := h.path;
	for(; p != nil && q != nil; (p, q) = (tl p, tl q)) {
		((n, s), (o, t)) := (hd p, hd q);
		if(n != o || relaid(s, t))
			return 0;
	}
	if(p != nil || q != nil)
		return 0;
	return at - h.at;
}

# node n's box in b, or the block with its first line, and where it is
find(b: ref Box, y, n: int): (ref Box, int)
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.node == n && k.pse == 0 && k.kind != Layout->Kinline && k.h > 0)
			return (k, y + k.y);
		(r, at) := find(k, y + k.y, n);
		if(r != nil)
			return (r, at);
	}
	if((at := linetop(b, n)) >= 0)
		return (b, y + at);
	return (nil, 0);
}

same(a, b: Len): int
{
	return a.kind == b.kind && a.px == b.px && a.pct == b.pct;
}

# whether what places or sizes a box is not as it was
relaid(a, b: ref St): int
{
	if(a == b)
		return 0;
	return a.position != b.position || a.tform != b.tform ||
		!same(a.top, b.top) || !same(a.right, b.right) || !same(a.bottom, b.bottom) || !same(a.left, b.left) ||
		!same(a.mt, b.mt) || !same(a.mr, b.mr) || !same(a.mb, b.mb) || !same(a.ml, b.ml) ||
		!same(a.pt, b.pt) || !same(a.pr, b.pr) || !same(a.pb, b.pb) || !same(a.pl, b.pl) ||
		!same(a.width, b.width) || !same(a.height, b.height) || !same(a.minwidth, b.minwidth) || !same(a.maxwidth, b.maxwidth) ||
		!same(a.minheight, b.minheight) || !same(a.maxheight, b.maxheight);
}
