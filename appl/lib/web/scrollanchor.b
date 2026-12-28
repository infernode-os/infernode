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
	draw = load Draw Draw->PATH;
	layout = l;
}

choice(root: ref Box, v: Rect): list of ref Held
{
	if(root == nil)
		return nil;
	r: list of ref Held;
	if(gone(root, v.min.x, v.min.y) && (h := choose(root, 0, v)) != nil)
		r = h :: nil;
	return scrollers(root, r);
}

# those of the scrollers in b that are scrolled
scrollers(b: ref Box, r: list of ref Held): list of ref Held
{
	if(b.node > 0 && b.pse == 0) {
		(sx, sy, cw, ch, nil, nil) := layout->scrollof(b);
		if((cw != 0 || ch != 0) && gone(b, sx, sy) && (h := choose(b, layout->scrollkey(b), Rect((0, 0), (cw, ch)))) != nil)
			r = h :: r;
	}
	for(i := 0; i < len b.kids; i++)
		r = scrollers(b.kids[i], r);
	return r;
}

# whether sc is scrolled the way its blocks go: one at the start of
# them has no anchor (2.4.1; zero-scroll-offset-002)
gone(sc: ref Box, x, y: int): int
{
	if(sc.orth != nil)
		return x != 0;
	return y != 0;
}

# The view a scroller has, as what is in it is laid out: down is the
# way its blocks go (a vertical flow's are in a frame painted turned)
View: adt {
	sc:	ref Box;	# the box that has what scrolls
	x, y:	int;	# where sc is in the view
	w, h:	int;	# the view's size
	end:	int;	# its blocks go up in that frame: vertical-lr's, turned over
	cw:	int;	# painted turned clockwise
	turned:	int;
};

# v: the view, in the page for the viewport (key 0), else its size alone
viewof(sc: ref Box, key: int, v: Rect): View
{
	in := sc.orth;
	if(in == nil) {
		if(key == 0)
			return View(sc, sc.x - v.min.x, sc.y - v.min.y, v.dx(), v.dy(), 0, 0, 0);
		return View(sc, -sc.bl, -sc.bt, v.dx(), v.dy(), 0, 0, 0);
	}
	end := in.st.wmode == Style->WMvlr || in.st.wmode == Style->WMslrin;
	cw := in.st.wmode != Style->WMslr;
	if(key != 0)
		return View(in, -in.bl, -in.bt, v.dy(), v.dx(), end, cw, 1);
	r := Rect((sc.x + sc.bl + sc.pl, sc.y + sc.bt + sc.pt), (sc.x + sc.w - sc.br - sc.pr, sc.y + sc.h - sc.bb - sc.pb));
	if(cw)
		return View(in, r.min.y - v.min.y, v.max.x - r.max.x, v.dy(), v.dx(), end, cw, 1);
	return View(in, v.max.y - r.max.y, r.min.x - v.min.x, v.dy(), v.dx(), end, cw, 1);
}

# the anchor of the scroller sc, scrollkey key
choose(sc: ref Box, key: int, v: Rect): ref Held
{
	if(sc.st == nil || sc.st.noanchor)
		return nil;
	w := viewof(sc, key, v);
	at := (w.x, w.y);
	if((p := sc.st.spadding) != nil && !w.turned) {	# (what is covered is not in view)
		(top, left) := (pad(p[0], w.h), pad(p[3], w.w));
		w.y -= top;
		w.x -= left;
		w.h -= top + pad(p[2], w.h);
		w.w -= left + pad(p[1], w.w);
	}
	(b, text) := examine(w, w.sc, w.x, w.y);
	if(b == nil)
		return nil;
	n := b.node;
	if(text > 0)
		n = text;
	(w.x, w.y) = at;
	(ok, y) := placed(w, b, text);
	if(!ok)
		return nil;
	return ref Held(key, n, y, pathof(b, w.sc));
}

pad(l: Len, whole: int): int
{
	if(l.kind == Style->Lauto)
		return 0;
	return int (l.px + l.pct * real whole);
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

# where b's border box is in what scrolls: (0, ...) for a box that does
# not scroll with it (positioned against something outside)
spot(b, sc: ref Box): (int, int, int)
{
	(x, y) := (0, 0);
	for(; b != nil && b != sc; b = b.parent) {
		if(b.kind != Layout->Kinline)	# (an inline box's content is placed in its block)
			(x, y) = (x + b.x, y + b.y);
		if(b.shell != nil || b.st != nil && b.st.position == Style->Pfixed)
			return (0, 0, 0);
	}
	return (b == sc, x, y);
}

# the edge of b (text: of the first line with that node) its blocks
# begin at, in the view
placed(w: View, b: ref Box, text: int): (int, int)
{
	(ok, nil, y) := spot(b, w.sc);
	if(!ok)
		return (0, 0);
	y += w.y;
	if(text > 0) {
		for(i := 0; i < len b.lines; i++)
			if(shows(b, i, text)) {
				if(w.end)
					return (1, y + b.lines[i].y + b.lines[i].h);
				return (1, y + b.lines[i].y);
			}
		return (0, 0);
	}
	if(w.end)
		y += b.h;
	return (1, y);
}

shows(b: ref Box, i, n: int): int
{
	fr := b.lines[i].frags;
	for(j := 0; j < len fr; j++)
		if(fr[j].box != nil && fr[j].box.node == n)
			return 1;
	return 0;
}

# the first of what is in b, itself at x, y, that is in view: all of
# it, or the deepest that is in part (2.2)
examine(w: View, b: ref Box, x, y: int): (ref Box, int)
{
	for(i := 0; i < len b.lines; i++) {
		l := b.lines[i];
		for(j := 0; j < len l.frags; j++) {
			f := l.frags[j];
			if(f.box == nil || f.box.pse != 0 || f.box.node <= 0)
				continue;
			if(f.kind == Layout->Fatomic) {
				if(f.box.kind == Layout->Kreplaced || (f.box.parent != nil && !isout(f.box))) {
					(d, text) := candidate(w, f.box, x + f.box.x, y + f.box.y);
					if(d != nil)
						return (d, text);
				}
				continue;
			}
			if(y + l.y + l.h > 0 && y + l.y < w.h && x + f.x + f.w > 0 && x + f.x < w.w && !unanchored(f.box, b))
				return (b, f.box.node);
		}
	}
	for(i = 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.kind == Layout->Ktext || b.lines != nil && !isout(k) && k.st != nil && k.st.float == Style->Fnone)
			continue;	# (in the lines)
		(kx, ky) := (x + k.x, y + k.y);
		if(k.parent != b) {
			ok: int;
			(ok, kx, ky) = spot(k, w.sc);
			if(!ok)
				continue;
			(kx, ky) = (kx + w.x, ky + w.y);
		}
		(d, text) := candidate(w, k, kx, ky);
		if(d != nil)
			return (d, text);
	}
	return (nil, 0);
}

isout(k: ref Box): int
{
	return k.st != nil && (k.st.position == Style->Pabsolute || k.st.position == Style->Pfixed);
}

# whether an inline box between a line's box and its block has no anchor
unanchored(k, b: ref Box): int
{
	for(; k != nil && k != b; k = k.parent)
		if(k.st != nil && k.st.noanchor)
			return 1;
	return 0;
}

# k, itself at x, y
candidate(w: View, k: ref Box, x, y: int): (ref Box, int)
{
	if(k.st == nil || k.st.noanchor || k.pse != 0 || k.st.position == Style->Pfixed || k.st.position == Style->Psticky)
		return (nil, 0);
	seen := y + k.h > 0 && y < w.h && (k.w == 0 || x + k.w > 0 && x < w.w);
	if(!seen && !spills(k))
		return (nil, 0);
	whole := seen && y >= 0 && y + k.h <= w.h && k.h > 0;
	if(!whole && k.orth == nil) {
		(d, text) := examine(w, k, x, y);
		if(d != nil)
			return (d, text);
	}
	if(k.node > 0 && seen && k.h > 0)
		return (k, 0);
	return (nil, 0);
}

# whether what is in b may show outside its box
spills(b: ref Box): int
{
	return b.st.overflowy == Style->Ovisible && (b.st.contain & Style->CTpaint) == 0 && len b.kids != 0;
}

moved(root: ref Box, v: Rect, h: ref Held): (int, int)
{
	sc := root;
	if(h.scroller != 0) {
		sc = nil;
		for(l := layout->boxes(root, h.scroller); l != nil; l = tl l)
			if((hd l).pse == 0 && sc == nil && (hd l).shell == nil)
				sc = hd l;
		if(sc == nil)
			return (0, 0);
		(nil, nil, cw, ch, nil, nil) := layout->scrollof(sc);
		v = Rect((0, 0), (cw, ch));
	}
	w := viewof(sc, h.scroller, v);
	b: ref Box;
	for(l := layout->boxes(root, h.node); l != nil && b == nil; l = tl l)
		if((hd l).pse == 0 && (hd l).kind != Layout->Kinline && (hd l).shell == nil && (hd l).h > 0)
			b = hd l;
	text := 0;
	if(b == nil && (b = lined(w.sc, h.node)) != nil)
		text = h.node;
	if(b == nil)
		return (0, 0);
	(ok, at) := placed(w, b, text);
	if(!ok || at == h.at)
		return (0, 0);
	p := pathof(b, w.sc);
	q := h.path;
	for(; p != nil && q != nil; (p, q) = (tl p, tl q)) {
		((n, s), (o, t)) := (hd p, hd q);
		if(n != o || s.noanchor || relaid(s, t))
			return (0, 0);
	}
	if(p != nil || q != nil)
		return (0, 0);
	d := at - h.at;
	if(!w.turned)
		return (0, d);
	if(w.cw)
		return (-d, 0);
	return (d, 0);
}

# the block in b with node n in its lines
lined(b: ref Box, n: int): ref Box
{
	for(i := 0; i < len b.lines; i++)
		if(shows(b, i, n))
			return b;
	for(i = 0; i < len b.kids; i++)
		if((r := lined(b.kids[i], n)) != nil)
			return r;
	return nil;
}

same(a, b: Len): int
{
	return a.kind == b.kind && a.px == b.px && a.pct == b.pct;
}

sametfs(a, b: array of ref Style->Tf): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++) {
		if(a[i] == b[i])
			continue;
		if(a[i] == nil || b[i] == nil || a[i].kind != b[i].kind || len a[i].v != len b[i].v || !same(a[i].x, b[i].x) || !same(a[i].y, b[i].y))
			return 0;
		for(j := 0; j < len a[i].v; j++)
			if(a[i].v[j] != b[i].v[j])
				return 0;
	}
	return 1;
}

# whether what places or sizes a box is not as it was
relaid(a, b: ref St): int
{
	if(a == b)
		return 0;
	return a.position != b.position || a.tform != b.tform || a.translated != b.translated || !same(a.tx, b.tx) || !same(a.ty, b.ty) || !sametfs(a.tfs, b.tfs) ||
		!same(a.top, b.top) || !same(a.right, b.right) || !same(a.bottom, b.bottom) || !same(a.left, b.left) ||
		!same(a.mt, b.mt) || !same(a.mr, b.mr) || !same(a.mb, b.mb) || !same(a.ml, b.ml) ||
		!same(a.pt, b.pt) || !same(a.pr, b.pr) || !same(a.pb, b.pb) || !same(a.pl, b.pl) ||
		!same(a.width, b.width) || !same(a.height, b.height) || !same(a.minwidth, b.minwidth) || !same(a.maxwidth, b.maxwidth) ||
		!same(a.minheight, b.minheight) || !same(a.maxheight, b.maxheight);
}
