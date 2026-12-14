implement Layout;

#
# Boxes.  See module/web/layout.m.
#
# The three passes are build (document to box tree), lay (box tree to
# geometry) and paint (geometry to pixels).  Each is a recursive walk;
# none keeps state between calls beyond the font and colour caches.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect, Path: import draw;
include "math.m";
	math: Math;
include "web/dom.m";
	dom: Dom;
	Doc, Node: import dom;
include "web/css.m";
	css: Css;
	Tok: import css;
include "web/style.m";
	style: Style;
	St, Len, Computed: import style;
include "outlinefont.m";
include "web/fonts.m";
include "bidi.m";
include "bufio.m";
	bufio: Bufio;
include "web/wordbreak.m";
	wordbreak: Wordbreak;
include "web/hyphen.m";
	hyphen: Hyphen;
include "imagefile.m";
	readsvg: RImagefile;
	imageremap: Imageremap;
	bidi: Bidi;
	fonts: Fonts;
	Typeface: import fonts;
include "web/layout.m";

display: ref Display;

objects: list of (int, int, string);

setobjects(objs: list of (int, int, string))
{
	objects = objs;
}

fontmod(): Fonts
{
	return fonts;
}

init(d: ref Display): string
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	math = load Math Math->PATH;
	dom = load Dom Dom->PATH;
	css = load Css Css->PATH;
	style = load Style Style->PATH;
	fonts = load Fonts Fonts->PATH;
	wordbreak = load Wordbreak Wordbreak->PATH;	# (without it, Thai breaks only at spaces)
	hyphen = load Hyphen Hyphen->PATH;	# (without it, hyphens: auto is manual)
	bidi = load Bidi Bidi->PATH;
	if(bidi != nil && bidi->init() != nil)
		bidi = nil;
	if(dom == nil || css == nil || style == nil || fonts == nil || math == nil)
		return sys->sprint("cannot load modules: %r");
	display = d;
	if((err := style->init()) != nil)
		return err;
	if((err = fonts->init(d)) != nil)
		return err;
	colors = array[Ncolors] of list of (int, ref Image);
	faces = array[Nfacecache] of list of (ref St, ref Typeface);
	return nil;
}

# ---- building the box tree ----

B: adt {
	d:	ref Doc;
	c:	ref Computed;
	counters:	list of ref Ctr;	# the counters in scope, innermost first
	qdepth:	int;		# quotes open (CSS 2.2 §12.3.2)
	f:	ref Dom->Flat;	# with shadow roots, the flat tree, whose children are boxed
	noreuse:	int;	# building inside what changes its descendants' boxes (reuse)
	wm:	int;		# the writing mode of the box being built's parent, then its own
	orthing:	int;	# building an element whose block flow direction is not its parent's
};

# A counter instance (CSS Lists 3 §4).  Its scope is the element that
# created it, that element's descendants and its following siblings with
# theirs; b.counters is cut back to an element's own list when the
# element ends, so what its descendants created goes out of scope and
# what it created itself stays for the siblings to come.
Ctr: adt {
	name:	string;
	val:	int;
	rev:	int;	# reversed: a list item counts down
	origin:	int;	# the node that instantiated it
	nested:	int;	# inside an ancestor's of the same name: for the subtree only
};

# How a placeholder is drawn: 1, dimmed as browsers draw one, or the
# colour ::placeholder gives it (0xRRGGBBAA, its opacity folded in);
# 0 when that makes it invisible.
placeholder(b: ref B, n: int): int
{
	if(b.c.placeholder == nil || (ps := b.c.placeholder[n]) == nil)
		return 1;
	c := ps.color;
	a := real (c & 255) * ps.opacity;
	if(a < 0.5)
		return 0;
	return c & ~255 | int a;
}

newbox(kind, inl, node: int, st: ref St): ref Box
{
	return ref Box(kind, inl, node, st, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0, nil, nil, nil, 0, 0, 0, 0.0, 0.0, 0.0, nil, nil, nil, nil, 0, 0, 0, 0, 0, 0.0, 0, 0.0, 0.0, 0,
		nil, nil, nil, nil, 0, 0, 0, nil, nil, 0, nil, 0, nil, 0, nil, nil, nil, nil);
}

# Boxes kept from the last build, by node, given back for a subtree
# nothing in has changed since: its elements' styles the same (restyle
# keeps an element's St when it restyles nothing in it), no node of it
# changed (Node.mgen, which each change of attributes, text or children
# sets), its children (in the flat tree, where there is one) the same
# nodes in the same order.  A page with scripts is built again and
# again, most of it each time as it was.  Not given back inside what
# changes its descendants' boxes as it builds (element1's nr), nor in a
# document whose content shows counters or quotes (what one shows comes
# from what went before it in the document, which reuse skips), nor
# when the objects or the environment the build is told of changed.
Reuse: adt {
	doc:	ref Doc;
	gen:	int;		# the document's generation at the last build
	ordered:	int;	# its content shows counters or quotes
	have:	array of byte;	# by node: built last time
	give:	array of byte;	# and its boxes can be given back (not built inside what changed them)
	boxes:	array of list of ref Box;	# what element gave it
	st, before, after, marker, fletter, fline:	array of ref St;	# the styles it was built from
	first:	array of int;	# its first child, as built
	next:	array of int;	# the child after it, as built
	text:	array of string;	# a text node's text
	seen:	array of byte;	# this build: 1 unchanged, 2 changed (reusable's memo)
	objects:	list of (int, int, string);
	envw, envh:	int;
};
reuses: list of ref Reuse;
reuse: ref Reuse;	# this build's, nil if nothing is to be given back or kept

reusefor(d: ref Doc, c: ref Computed)
{
	r: ref Reuse;
	keep: list of ref Reuse;
	k := 0;
	for(l := reuses; l != nil; l = tl l)
		if((hd l).doc == d)
			r = hd l;
		else if(k++ < 3)
			keep = hd l :: keep;	# (a page and its frames)
	if(r == nil) {
		r = ref Reuse;
		r.doc = d;
		r.gen = -1;	# (nothing built yet: nothing to give back)
	}
	reuses = r :: keep;
	ew, eh: int;
	if(layenv != nil)
		(ew, eh) = (layenv.width, layenv.height);
	if(!sameobjects(r.objects, objects) || ew != r.envw || eh != r.envh)
		r.gen = -1;
	(r.objects, r.envw, r.envh) = (objects, ew, eh);
	if(r.ordered)
		r.gen = -1;
	if(len r.have < d.n) {
		n := d.n + d.n/4 + 16;
		r.have = growb(r.have, n);
		r.give = growb(r.give, n);
		r.boxes = growl(r.boxes, n);
		(r.st, r.before, r.after) = (grows(r.st, n), grows(r.before, n), grows(r.after, n));
		(r.marker, r.fletter, r.fline) = (grows(r.marker, n), grows(r.fletter, n), grows(r.fline, n));
		r.first = growi(r.first, n);
		r.next = growi(r.next, n);
		r.text = growt(r.text, n);
	}
	r.seen = array[len r.have] of {* => byte 0};
	if(r.gen < 0)
		for(i := 0; i < len r.have; i++)
			r.have[i] = r.give[i] = byte 0;
	reuse = r;
	if(!reuseon)
		reuse = nil;	# (built as from nothing, and nothing kept: a check's tree)
}

reuseon := 1;

# A document no longer shown: the boxes kept to give back, its words,
# the caches answered from its tree.  Kept, a session's last pages
# stayed whole (reuses keeps four documents, for a page's frames): a
# long page left for about:blank held 85 MB.
forgetdoc(d: ref Doc)
{
	if(d == nil)
		return;
	keep: list of ref Reuse;
	for(l := reuses; l != nil; l = tl l)
		if((hd l).doc != d)
			keep = hd l :: keep;
	reuses = nil;
	for(; keep != nil; keep = tl keep)
		reuses = hd keep :: reuses;
	if(reuse != nil && reuse.doc == d)
		reuse = nil;
	if(tsegdoc == d) {
		tsegs = nil;
		tsegdoc = nil;
	}
	if(facedoc == d) {
		faces = array[Nfacecache] of list of (ref St, ref Typeface);
		facedoc = nil;
	}
	if(langdoc == d) {
		langs = nil;
		langdoc = nil;
	}
	if(hroot != nil && hroot.doc == d)
		hroot = nil;
	if(proot != nil && proot.doc == d)
		proot = nil;
}

setreuse(on: int)
{
	reuseon = on;
}

reusedone(d: ref Doc)
{
	if(reuse != nil) {
		reuse.gen = d.gen;
		reuse.seen = nil;
	}
	reuse = nil;
}

# the document's content shows counters or quotes: never reuse in it
ordered(d: ref Doc)
{
	for(l := reuses; l != nil; l = tl l)
		if((hd l).doc == d)
			(hd l).ordered = 1;
}

sameobjects(a, b: list of (int, int, string)): int
{
	for(; a != nil && b != nil; (a, b) = (tl a, tl b)) {
		(n1, k1, u1) := hd a;
		(n2, k2, u2) := hd b;
		if(n1 != n2 || k1 != k2 || u1 != u2)
			return 0;
	}
	return a == nil && b == nil;
}

# whether node n's boxes can be given back: it and everything under it
# as when it was built
reusable(b: ref B, n: int): int
{
	r := reuse;
	if(r.gen < 0 || n <= 0 || n >= len r.have || n >= len b.c.st)
		return 0;
	case int r.seen[n] {
	1 =>
		return 1;
	2 =>
		return 0;
	}
	ok := unchanged(b, n);
	if(ok)
		r.seen[n] = byte 1;
	else
		r.seen[n] = byte 2;
	return ok && r.give[n] != byte 0;
}

# whether n's subtree is as built last time (its boxes given back or not)
same(b: ref B, n: int): int
{
	r := reuse;
	if(n <= 0 || n >= len r.have || n >= len b.c.st)
		return 0;
	case int r.seen[n] {
	1 =>
		return 1;
	2 =>
		return 0;
	}
	ok := unchanged(b, n);
	if(ok)
		r.seen[n] = byte 1;
	else
		r.seen[n] = byte 2;
	return ok;
}

unchanged(b: ref B, n: int): int
{
	r := reuse;
	nd := b.d.nodes[n];
	if(nd.mgen > r.gen || r.have[n] == byte 0)
		return 0;
	case nd.kind {
	Dom->Text =>
		return r.text[n] == nd.text;
	Dom->Element =>
		c := b.c;
		if(c.st[n] != r.st[n] || c.before[n] != r.before[n] || c.after[n] != r.after[n] ||
		   c.marker[n] != r.marker[n] || c.firstletter[n] != r.fletter[n] || c.firstline[n] != r.fline[n])
			return 0;
		if(c.st[n] != nil && c.st[n].listimage != nil)
			return 0;	# its marker is its image once that has come
		if(c.st[n] != nil && c.st[n].smgroup)
			return 0;	# its scroll markers are its descendants'
		if(c.dcontent != nil && c.dcontent[n] != nil)
			return 0;	# a details element: its content's box is its ::details-content's, which reuse does not keep
	* =>
		return 1;
	}
	k := nd.first;
	if(b.f != nil)
		k = b.f.first[n];
	if(k != r.first[n])
		return 0;
	for(; k != 0; k = nextkid(b, k)) {
		if(k >= len r.have || nextkid(b, k) != r.next[k])
			return 0;
		if(b.d.nodes[k].kind == Dom->Element) {
			if(!same(b, k))
				return 0;
		} else if(b.d.nodes[k].kind == Dom->Text && (r.have[k] == byte 0 || r.text[k] != b.d.nodes[k].text || b.d.nodes[k].mgen > r.gen))
			return 0;
	}
	return 1;
}

# what was built for n, kept for the next build
reused(b: ref B, n: int, l: list of ref Box)
{
	r := reuse;
	if(n <= 0 || n >= len r.have)
		return;
	c := b.c;
	r.have[n] = byte 1;
	r.give[n] = byte (b.noreuse == 0);
	r.boxes[n] = l;
	(r.st[n], r.before[n], r.after[n]) = (c.st[n], c.before[n], c.after[n]);
	(r.marker[n], r.fletter[n], r.fline[n]) = (c.marker[n], c.firstletter[n], c.firstline[n]);
}

# n's children as built: its first, each one's next, a text node's text
reusekids(b: ref B, n, first: int)
{
	r := reuse;
	if(n <= 0 || n >= len r.have)
		return;
	r.first[n] = first;
	for(k := first; k != 0; k = nextkid(b, k))
		if(k < len r.have) {
			r.next[k] = nextkid(b, k);
			if(b.d.nodes[k].kind == Dom->Text) {
				r.text[k] = b.d.nodes[k].text;
				r.have[k] = byte 1;
			}
		}
}

growb(a: array of byte, n: int): array of byte
{
	r := array[n] of {* => byte 0};
	if(a != nil)
		r[0:] = a;
	return r;
}

growl(a: array of list of ref Box, n: int): array of list of ref Box
{
	r := array[n] of list of ref Box;
	if(a != nil)
		r[0:] = a;
	return r;
}

grows(a: array of ref St, n: int): array of ref St
{
	r := array[n] of ref St;
	if(a != nil)
		r[0:] = a;
	return r;
}

growi(a: array of int, n: int): array of int
{
	r := array[n] of {* => 0};
	if(a != nil)
		r[0:] = a;
	return r;
}

growt(a: array of string, n: int): array of string
{
	r := array[n] of string;
	if(a != nil)
		r[0:] = a;
	return r;
}

build(d: ref Doc, c: ref Computed): ref Box
{
	nbuilt++;
	curdoc = d;
	root := d.root();
	if(root == 0 || c.st[root] == nil)
		return newbox(Kblock, 0, 0, style->anon(nil, Style->Dblock));
	b := ref B(d, c, nil, 0, dom->flat(d), 0, Style->WMhtb, 0);	# (a vertical root: a shell in the horizontal initial containing block)
	reusefor(d, c);
	colgs = nil;
	l := element(b, root);
	reusedone(d);
	if(l == nil) {
		# display: none on the root: nothing, not even its background
		# (Backgrounds 3 §2.11.2; CSS 2.2's root-box-003 wanted otherwise)
		r := newbox(Kblock, 0, 0, style->anon(nil, Style->Dblock));
		r.doc = d;
		return r;
	}
	if(tl l != nil) {
		# the root's ::scroll-button()s: in the initial containing
		# block, which has no box of its own: after its content
		# (root-scroll-button)
		r := hd l;
		n := 0;
		for(k := tl l; k != nil; k = tl k)
			n++;
		nk := array[len r.kids + n] of ref Box;
		nk[0:] = r.kids;
		n = len r.kids;
		for(k = tl l; k != nil; k = tl k)
			nk[n++] = hd k;
		r.kids = nk;
	}
	setparents(hd l, 0);
	(hd l).doc = d;
	bodyoverflow(hd l);
	return hd l;
}

# The body's overflow, when the root's is visible, is the viewport's
# (Overflow 3 §3.4): the body itself is then visible, a box like any
# other, no formatting context of its own (its margins collapse with
# its children's)
bodyoverflow(r: ref Box)
{
	if(!istag(r, Dom->Thtml) || r.st.overflowx != Style->Ovisible || r.st.overflowy != Style->Ovisible)
		return;
	for(i := 0; i < len r.kids; i++) {
		b := r.kids[i];
		if(!istag(b, Dom->Tbody))
			continue;
		# nor when either has layout or paint containment (Contain 2 �3.2, �3.4)
		if(!domfirstbody(b.node) || (b.st.contain | r.st.contain) & (Style->CTpaint | Style->CTlayout))
			return;
		if(b.st.overflowx != Style->Ovisible || b.st.overflowy != Style->Ovisible) {
			st := ref *b.st;
			(st.overflowx, st.overflowy) = (Style->Ovisible, Style->Ovisible);
			b.st = st;
		}
		return;
	}
}

# b is the root's first body child, the one whose overflow may be the
# viewport's (a second body is a box like any other, overflow-body-propagation-014)
firstbody(b: ref Box): int
{
	if(!istag(b, Dom->Tbody) || b.parent == nil || !istag(b.parent, Dom->Thtml))
		return 0;
	return domfirstbody(b.node);
}

# node n is the first body element among its parent's children (the
# document's body, HTML �3.1.3), whether or not that one has a box
domfirstbody(n: int): int
{
	p := curdoc.nodes[n].parent;
	if(p <= 0 || p >= curdoc.n || curdoc.nodes[p] == nil)
		return 0;
	for(c := curdoc.nodes[p].first; c > 0 && c < curdoc.n && curdoc.nodes[c] != nil; c = curdoc.nodes[c].next) {
		nd := curdoc.nodes[c];
		if(nd.tag == Dom->Tbody && nd.ns == Dom->HTML)
			return c == n;
	}
	return 0;
}

# fcb: an ancestor is the containing block of fixed boxes (a transform,
# a filter, layout or paint containment: CSS Transforms 1 §2, Filter
# Effects 1 §2, Containment 2 §3), so a fixed box under it is an
# absolutely positioned one, against that ancestor
setparents(b: ref Box, fcb: int)
{
	if(isfixedcb(b.st) && b.kind != Ktext)
		fcb = 1;
	if(b.orth != nil) {
		# its content: a tree of its own, laid out by itself
		b.orth.parent = nil;
		setparents(b.orth, fcb);
	}
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		k.parent = b;
		if(fcb && k.st.position == Style->Pfixed) {
			st := ref *k.st;
			st.position = Style->Pabsolute;
			k.st = st;
		}
		setparents(k, fcb);
	}
}

isfixedcb(st: ref St): int
{
	return st.translated || st.filter != nil || st.contain & (Style->CTpaint|Style->CTlayout);
}

# whether b is the containing block of the absolutely positioned boxes
# in it: positioned, or one that holds fixed ones too
isabscb(b: ref Box): int
{
	return ispositioned(b) || isfixedcb(b.st) && b.kind != Ktext;
}

# Out of flow: floats and absolutely positioned boxes.
isfloat(x: ref Box): int
{
	return x.st.float != Style->Fnone && x.kind != Ktext && x.kind != Kinline;
}

isabs(x: ref Box): int
{
	return x.st.position == Style->Pabsolute || x.st.position == Style->Pfixed;
}

isoof(x: ref Box): int
{
	return x.kind != Ktext && x.kind != Kmarker && (isabs(x) || isfloat(x));
}

# an in-flow block-level box
isblocklevel(x: ref Box): int
{
	return !x.inl && !isoof(x);
}

# an element laid out as an inline-block when it is display: inline
inlinedblock(tag: int): int
{
	case tag {
	Dom->Tbutton or Dom->Ttextarea or Dom->Tfieldset or Dom->Tselect or Dom->Tinput =>
		return 1;
	}
	return 0;
}

# The box kind a display value makes, and whether it is inline-level.
boxkind(st: ref St): (int, int)
{
	kind := Kblock;
	inl := 0;
	case st.display {
	Style->Dinline =>
		kind = Kinline;
		inl = 1;
	Style->Dinlineblock =>
		inl = 1;
	Style->Dflex =>
		kind = Kflex;
	Style->Dinlineflex =>
		kind = Kflex;
		inl = 1;
	Style->Dgrid =>
		kind = Kgrid;
	Style->Dinlinegrid =>
		kind = Kgrid;
		inl = 1;
	Style->Dgridlanes =>
		kind = Kgrid;
	Style->Dinlinegridlanes =>
		kind = Kgrid;
		inl = 1;
	Style->Dtable =>
		kind = Ktable;
	Style->Dinlinetable =>
		kind = Ktable;
		inl = 1;
	Style->Dtablerow =>
		kind = Krow;
	Style->Dtablecell =>
		kind = Kcell;
	}
	return (kind, inl);
}

# The boxes an element generates (usually one; none for display:none,
# several for display:contents or an inline split around a block).
element(b: ref B, n: int): list of ref Box
{
	if(reuse != nil && b.noreuse == 0 && reusable(b, n))
		return reuse.boxes[n];
	l := element1(b, n);
	if(reuse != nil)
		reused(b, n, l);
	return l;
}

# An element whose block flow direction is not its parent's is an
# orthogonal flow root (Writing Modes 3 §7): a shell, sized and placed
# as a replaced box in its parent's flow, holds the element's own box,
# which is laid out across, in a frame where its lines run left to
# right (xpose), and painted turned a quarter
element1(b: ref B, n: int): list of ref Box
{
	st := b.c.st[n];
	if(st == nil || st.display == Style->Dnone || st.display == Style->Dcontents)
		return element1a(b, n);
	pwm := b.wm;
	orth := vert(st.wmode) != vert(pwm) && orthok(st);
	(b.wm, b.orthing) = (st.wmode, orth);
	nr := vert(st.wmode);
	b.noreuse += nr;
	l := element1a(b, n);
	b.noreuse -= nr;
	b.wm = pwm;
	b.orthing = 0;
	if(!orth)
		return l;
	r: list of ref Box;
	for(; l != nil; l = tl l) {
		k := hd l;
		if(k.node == n && (k.kind == Kblock || k.kind == Kflex || k.kind == Kgrid || k.kind == Ktable))
			k = orthshell(k, pwm);
		r = k :: r;
	}
	return rev(r);
}

vert(wm: int): int
{
	return wm != Style->WMhtb;
}

# what can be an orthogonal flow root here: not a table's parts, nor a
# ruby's
orthok(st: ref St): int
{
	case st.display {
	Style->Dtablerow or Style->Dtablecell or Style->Dtablerowgroup or Style->Dtableheadergroup or
	Style->Dtablefootergroup or Style->Dtablecolumn or Style->Dtablecolumngroup or Style->Dtablecaption =>
		return 0;
	}
	return 1;
}

# a padding in pixels, or -1.0
pxlen(l: Len): real
{
	if(l.kind == Style->Lpx && l.pct == 0.0)
		return l.px;
	return -1e9;
}

# a padding's length where it is one (a percentage, of what the
# shell's parent does not say here, none)
padres(l: Len): real
{
	if(l.kind == Style->Lpx)
		return l.px;
	return 0.0;
}

# a content-box size as a border-box one, with px of padding and b of
# border; auto where that cannot be said
bblen(l: Len, px: real, b: int): Len
{
	case l.kind {
	Style->Lpx =>
		if(px < 0.0)
			return St.new().width;
		l.px += px + real b;
		return l;
	Style->Lcalc =>
		if(px < 0.0)
			return St.new().width;
		if(px + real b != 0.0 && l.e != nil)
			l.e = ref Style->Expr('+', 0.0, 0.0, array[] of {l.e, ref Style->Expr('n', px + real b, 0.0, nil)});
	}
	return l;
}

orthshell(k: ref Box, pwm: int): ref Box
{
	st := k.st;
	init := St.new();
	# the shell: the element's place in its parent's flow, its margins,
	# position and float; nothing drawn
	ss := ref *st;
	(ss.bt, ss.br, ss.bb, ss.bl) = (0, 0, 0, 0);
	(ss.bst, ss.bsr, ss.bsb, ss.bsl) = (init.bst, init.bst, init.bst, init.bst);
	(ss.pt, ss.pr, ss.pb, ss.pl) = (init.pt, init.pt, init.pt, init.pt);
	(ss.rtl, ss.rtr, ss.rbr, ss.rbl) = (init.rtl, init.rtl, init.rtl, init.rtl);
	# the element's sizes are its border box's, as its parent's flex or
	# grid sees them, when that is what they say
	if(!st.borderbox) {
		ss.borderbox = 1;
		hx := pxlen(st.pl) + pxlen(st.pr);
		vx := pxlen(st.pt) + pxlen(st.pb);
		ss.width = bblen(st.width, hx, st.bl + st.br);
		ss.minwidth = bblen(st.minwidth, hx, st.bl + st.br);
		ss.maxwidth = bblen(st.maxwidth, hx, st.bl + st.br);
		ss.height = bblen(st.height, vx, st.bt + st.bb);
		ss.minheight = bblen(st.minheight, vx, st.bt + st.bb);
		ss.maxheight = bblen(st.maxheight, vx, st.bt + st.bb);
	}
	if(k.kind == Ktable) {
		# a table is as large as its columns need
		(ss.width, ss.height) = (init.width, init.height);
		(ss.maxwidth, ss.maxheight) = (init.maxwidth, init.maxheight);
	}
	# (its overflow kept: a scroll container to its parent too, its own
	# clip its inner box's)
	ss.bgcolor = init.bgcolor;
	ss.bg = nil;
	ss.bgexpr = nil;
	ss.shadows = nil;
	ss.outlinew = 0;
	ss.outlines = init.outlines;
	# (its aspect-ratio kept: whether its parent stretches it)
	ss.bkeep = nil;
	ss.bimage = nil;
	ss.wmode = pwm;
	# size containment is its inner box's, which has the padding and
	# border (contain-intrinsic-size-008)
	ss.contain &= ~(Style->CTsize|Style->CTinlinesize);
	(ss.cisw, ss.cish) = (init.cisw, init.cish);
	# the element's own box: what the shell does not
	is := ref *st;
	(is.mt, is.mr, is.mb, is.ml) = (init.mt, init.mt, init.mt, init.mt);
	# (relative and a stacking context: what is positioned in it is
	# laid out and painted with it, in its frame)
	is.position = Style->Prelative;
	(is.top, is.right, is.bottom, is.left) = (init.top, init.top, init.top, init.top);
	is.float = Style->Fnone;
	is.clear = init.clear;
	is.translated = 0;
	is.tfs = nil;
	is.opacity = 1.0;
	is.filter = nil;
	is.zauto = 0;
	is.z = 0;
	is.ctx = 0;
	is.clipinset = nil;
	is.clippoly = nil;
	is.cliprect = nil;
	is.mask = nil;
	if(is.display == Style->Dinlineblock)
		is.display = Style->Dblock;
	else if(is.display == Style->Dinlineflex)
		is.display = Style->Dflex;
	else if(is.display == Style->Dinlinegrid)
		is.display = Style->Dgrid;
	else if(is.display == Style->Dinlinegridlanes)
		is.display = Style->Dgridlanes;
	else if(is.display == Style->Dinlinetable)
		is.display = Style->Dtable;
	sh := newbox(Kreplaced, k.inl, k.node, ss);
	sh.orth = k;
	k.orthcb = st.position == Style->Pstatic;
	k.st = is;
	k.inl = 0;
	if(vert(st.wmode))
		xposetree(k);
	return sh;
}

# the boxes of a vertical subtree given the styles their layout across
# sees; a shell is its parent's, its content in its own frame
xposetree(b: ref Box)
{
	turned := b.st != nil && lrmode(b.st.wmode);
	if(b.st != nil && !b.st.xposed)
		b.st = xpose(b.st);
	if(b.fl != nil && !b.fl.xposed)
		b.fl = xpose(b.fl);
	xposekids(b, turned);
}

# turned: the subtree is turned over once laid out (mirror), as
# vertical-lr's is.  A vertical-rl box in it is not (mirror stops at
# it), its block-axis margins given where the turning puts them; below
# that, vertical-lr is laid out with vertical-rl's edges, each on its
# side, as nothing turns it over (its lines are not reversed;
# grid-self-baseline-002 and its reference)
xposekids(b: ref Box, turned: int)
{
	if(b.orth != nil)
		return;
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.st == nil || k.st.xposed) {
			xposekids(k, turned);
			continue;
		}
		kt := turned;
		if(vert(k.st.wmode) && k.orth == nil && lrmode(k.st.wmode) != turned) {
			kt = 0;
			if(turned) {
				t := xpose(k.st);
				(t.mt, t.mb) = (t.mb, t.mt);
				(t.top, t.bottom) = (t.bottom, t.top);
				k.st = t;
			} else {
				t := ref *k.st;
				wm := t.wmode;
				t.wmode = Style->WMvrl;
				t = xpose(t);
				t.wmode = wm;
				k.st = t;
			}
		} else
			k.st = xpose(k.st);
		if(k.fl != nil && !k.fl.xposed)
			k.fl = xpose(k.fl);
		xposekids(k, kt);
	}
}

# a vertical writing mode whose blocks go left to right: laid out as
# vertical-rl's and turned over (mirror)
lrmode(wm: int): int
{
	return wm == Style->WMvlr || wm == Style->WMslr;
}

# a style as a box of a vertical writing mode laid out across sees it:
# its inline axis is x, its block axis y; vertical-rl's block start
# (right) is the top, vertical-lr's (left) too, mirrored once laid out
xpose(s: ref St): ref St
{
	t := ref *s;
	t.xposed = 1;
	if(s.wmode == Style->WMslr)
		t.dirrtl = !s.dirrtl;	# its inline start the bottom: the far end of x laid out across (flexbox-writing-mode-slr)
	(t.width, t.height) = (s.height, s.width);
	(t.minwidth, t.minheight) = (s.minheight, s.minwidth);
	(t.maxwidth, t.maxheight) = (s.maxheight, s.maxwidth);
	if(s.aspect > 0.0)
		t.aspect = 1.0 / s.aspect;
	(t.cisw, t.cish) = (s.cish, s.cisw);
	(t.overflowx, t.overflowy) = (s.overflowy, s.overflowx);
	(t.objx, t.objy) = (s.objy, s.objx);
	if(s.wmode == Style->WMvlr || s.wmode == Style->WMslr) {
		# top, right, bottom, left from left, bottom, right, top
		(t.mt, t.mr, t.mb, t.ml) = (s.ml, s.mb, s.mr, s.mt);
		(t.pt, t.pr, t.pb, t.pl) = (s.pl, s.pb, s.pr, s.pt);
		(t.bt, t.br, t.bb, t.bl) = (s.bl, s.bb, s.br, s.bt);
		(t.bst, t.bsr, t.bsb, t.bsl) = (s.bsl, s.bsb, s.bsr, s.bst);
		(t.bct, t.bcr, t.bcb, t.bcl) = (s.bcl, s.bcb, s.bcr, s.bct);
		(t.top, t.right, t.bottom, t.left) = (s.left, s.bottom, s.right, s.top);
		(t.rtl, t.rtr, t.rbr, t.rbl) = (s.rtl, s.rbl, s.rbr, s.rtr);
		if(s.bkeep != nil) {
			k := s.bkeep;
			t.bkeep = array[] of {k[3], k[2], k[1], k[0], k[7], k[6], k[5], k[4]};
		}
	} else {
		# from right, bottom, left, top
		(t.mt, t.mr, t.mb, t.ml) = (s.mr, s.mb, s.ml, s.mt);
		(t.pt, t.pr, t.pb, t.pl) = (s.pr, s.pb, s.pl, s.pt);
		(t.bt, t.br, t.bb, t.bl) = (s.br, s.bb, s.bl, s.bt);
		(t.bst, t.bsr, t.bsb, t.bsl) = (s.bsr, s.bsb, s.bsl, s.bst);
		(t.bct, t.bcr, t.bcb, t.bcl) = (s.bcr, s.bcb, s.bcl, s.bct);
		(t.top, t.right, t.bottom, t.left) = (s.right, s.bottom, s.left, s.top);
		(t.rtl, t.rtr, t.rbr, t.rbl) = (s.rtr, s.rbr, s.rbl, s.rtl);
		if(s.bkeep != nil) {
			k := s.bkeep;
			t.bkeep = array[] of {k[1], k[2], k[3], k[0], k[5], k[6], k[7], k[4]};
		}
	}
	return t;
}

element1a(b: ref B, n: int): list of ref Box
{
	st := b.c.st[n];
	if(st == nil || st.display == Style->Dnone)
		return nil;
	nd := b.d.nodes[n];
	if(st.display == Style->Dcontents && unboxable(b.d, nd))
		return nil;	# a replaced element or form control has no contents to show: none (Display 3 Appendix B; display-contents-suppression-dynamic-001)
	if(st.display == Style->Dcontents) {
		# no box, but its ::before and ::after are there (Display 3
		# �2.8; display-contents-dynamic-before-after-001)
		cl := children(b, n, st);
		if((cbs := b.c.before[n]) != nil && (cgb := generated(b, n, cbs)) != nil)
			cl = cgb :: cl;
		if((cas := b.c.after[n]) != nil && (cga := generated(b, n, cas)) != nil) {
			r: list of ref Box;
			for(; cl != nil; cl = tl cl)
				r = hd cl :: r;
			cl = rev(cga :: r);
		}
		return cl;
	}
	if(st.display >= Style->Dtablerowgroup && st.display <= Style->Dtablecaption && widget(b.d, nd)) {
		# a replaced element or a form control given a layout-internal
		# display is inline (Display 3 §2.4; display-table-cell-on-button)
		st = ref *st;
		st.display = Style->Dinline;
	} else if((st.display == Style->Dlistitem || st.inlineli) && nd.ns == Dom->HTML && nd.tag == Dom->Tfieldset) {
		# a fieldset's display is flow-root or inline-block: no marker
		# (HTML §15.3.13; fieldset-list-item)
		st = ref *st;
		if(st.display == Style->Dlistitem)
			st.display = Style->Dblock;
		st.inlineli = 0;
	} else if(st.display >= Style->Dtablerowgroup && st.display <= Style->Dtablecaption && nd.ns == Dom->HTML && nd.tag == Dom->Tfieldset) {
		# a fieldset: a block (as Blink has it; table-display-on-fieldset)
		st = ref *st;
		st.display = Style->Dblock;
	}
	if((r := replaced(b, n, st)) != nil) {
		# its counters count, a list item's too, though it has no
		# marker (list-item-definition)
		ctrprops(b, n, st, islistitem(st));
		return r :: nil;
	}
	(kind, inl) := boxkind(st);
	if(kind == Kinline && nd.ns == Dom->HTML && inlinedblock(nd.tag))
		kind = Kblock;	# a form control or fieldset is never an inline box: inline-block (display-inline-on-block-container)
	if(kind == Kblock && !inl && nd.ns == Dom->HTML && nd.tag == Dom->Tbutton && st.width.kind == Style->Lauto && !st.xposed && st.position != Style->Pabsolute && st.position != Style->Pfixed &&
	   nd.parent > 0 && (ps := b.c.st[nd.parent]) != nil && (pk := boxkind(ps).t0) != Kflex && pk != Kgrid) {
		# a button's width is its content's even made a block: it
		# does not fill its line (HTML §15.5.4; flex-aspect-ratio-042),
		# though a grid stretches it (grid-items-sizing-alignment-001)
		st = ref *st;
		st.width = Style->Len(Style->Lfit, 0.0, 0.0, nil);
	}
	if(kind == Kinline && b.orthing)
		kind = Kblock;	# an inline across its parent's lines is an inline-block (Writing Modes 3 §3.1)
	if(nd.tag == Dom->Tbr && nd.ns == Dom->HTML)
		return newbox(Kbr, 1, n, st) :: nil;
	if(nd.tag == Dom->Twbr && nd.ns == Dom->HTML) {
		# a line break opportunity: as a zero-width space (HTML §4.5.29)
		t := newbox(Ktext, 1, n, st);
		t.text = "\u200B";
		return t :: nil;
	}
	if(nd.tag == Dom->Ttextarea && nd.ns == Dom->HTML)
		case st.whitespace {
		Style->Wnormal or Style->Wpreline =>
			# a textarea keeps its spaces and newlines whatever
			# white-space says; only wrapping is the property's
			# (textarea-always-preserves-spaces-001)
			st = ref *st;
			st.whitespace = Style->Wprewrap;
		Style->Wnowrap =>
			st = ref *st;
			st.whitespace = Style->Wpre;
		}
	box := newbox(kind, inl, n, st);
	# (ol, ul and menu reset list-item by the UA sheet; start= and reversed are hints)
	ctrprops(b, n, st, islistitem(st));
	own := b.counters;
	# what changes its descendants' boxes as it is built, which reuse
	# must not hand back changed already: an outside marker put in its
	# first line's box, ::first-letter's split of its first text, an
	# inline's opacity or filter copied into the blocks it holds
	nr := st.display == Style->Dlistitem && !st.listinside ||
		(kind == Kblock || kind == Kcell) && b.c.firstletter[n] != nil ||
		kind == Kinline && (st.filter != nil || st.opacity < 1.0);
	b.noreuse += nr;
	kids: list of ref Box;
	if(st.display == Style->Dlistitem || st.inlineli && kind == Kblock)
		kids = marker(b, n, st, 0) :: nil;	# (inline flow-root list-item: outside, as a block's)
	else if(st.inlineli) {
		# an inline list item's marker is inside it
		m := marker(b, n, st, 0);
		m.st = ref *m.st;
		m.st.listinside = 1;
		kids = m :: nil;
	}
	if((bs := b.c.before[n]) != nil && (gb := generated(b, n, bs)) != nil)
		kids = gb :: kids;
	for(l := children(b, n, st); l != nil; l = tl l)
		kids = hd l :: kids;
	if((as := b.c.after[n]) != nil && (ga := generated(b, n, as)) != nil)
		kids = ga :: kids;
	b.noreuse -= nr;
	b.counters = ctrleave(own, n);
	kids = rev(kids);
	if(b.c.dcontent != nil && (ds := b.c.dcontent[n]) != nil && ds.display != Style->Dcontents)
		kids = detailscontent(b, n, ds, kids);
	if(kind == Kinline) {
		# cells in it go in an anonymous inline table first (§17.2.1);
		# then an inline box around blocks is split into inline pieces
		# either side of them (CSS 2.2 §9.2.1.1)
		kids = orphans(box, kids);
		hasblock := 0;
		for(l = kids; l != nil; l = tl l)
			if(isblocklevel(hd l))
				hasblock = 1;
		if(hasblock)
			return splitinline(box, kids);
	}
	if(islistitem(st) && kind == Kblock)
		kids = placemarker(kids);
	box.kids = fixkids(box, kids);
	if((kind == Kblock || kind == Kcell) && (fs := b.c.firstletter[n]) != nil)
		firstletter(box, fs);
	if(kind == Kblock || kind == Kcell)
		box.fl = b.c.firstline[n];
	# its ::scroll-button()s, boxes beside it after it (Overflow 5 �3.3;
	# scroll-buttons-layout-parent)
	after: list of ref Box;
	if(b.c.sbutton != nil && (sb := b.c.sbutton[n]) != nil)
		for(i := len sb - 1; i >= 0; i--)
			if(sb[i] != nil && (g := generated(b, n, sb[i])) != nil)
				after = g :: after;
	if(st.smgroup && b.c.smgroup != nil && isscroller(box)) {
		g := smgroupbox(b, n);
		if(b.c.colmarker != nil && b.c.colmarker[n] != nil)
			colgs = ref Colg(g, box, ref *b, n, g.kids, -1, 0, ctrcopy(b.counters)) :: colgs;	# its columns' markers, once they are counted
		if(st.smgroup == 1)
			return g :: box :: after;
		# the buttons before the group after it (scroll-buttons-enabled)
		r := g :: nil;
		for(l := rev(after); l != nil; l = tl l)
			r = hd l :: r;
		return box :: r;
	}
	return box :: after;
}

unboxable(d: ref Dom->Doc, nd: ref Dom->Node): int
{
	if(nd.ns == Dom->SVG)
		return nd.name == "svg" && (nd.parent == 0 || d.nodes[nd.parent].ns != Dom->SVG);	# an outer svg (display-contents-svg-elements)
	if(nd.ns != Dom->HTML)
		return 0;
	case nd.tag {
	Dom->Tbr or Dom->Twbr or Dom->Tmeter or Dom->Tprogress or Dom->Tcanvas or Dom->Tembed or Dom->Tobject or
	Dom->Taudio or Dom->Tiframe or Dom->Timg or Dom->Tvideo or Dom->Tframe or Dom->Tframeset or
	Dom->Tinput or Dom->Ttextarea or Dom->Tselect =>
		return 1;
	}
	return 0;
}

# a replaced element or form control: what a layout-internal display
# does not reach
widget(d: ref Dom->Doc, nd: ref Dom->Node): int
{
	if(nd.ns == Dom->HTML && (nd.tag == Dom->Tbutton || nd.tag == Dom->Tbr || nd.tag == Dom->Twbr || nd.tag == Dom->Tframeset))
		return nd.tag == Dom->Tbutton;
	return unboxable(d, nd);
}

# A details element's children but its summary, in the box of its
# ::details-content (HTML §15.3.12), after the summary; its own
# ::before and ::after stay outside (details-pseudo-elements-001, -003)
detailscontent(b: ref B, n: int, ds: ref St, kids: list of ref Box): list of ref Box
{
	sum := 0;
	for(m := b.d.nodes[n].first; m != 0; m = b.d.nodes[m].next)
		if(b.d.nodes[m].kind == Dom->Element && b.d.nodes[m].tag == Dom->Tsummary && b.d.nodes[m].ns == Dom->HTML) {
			sum = m;
			break;
		}
	pre, in, post: list of ref Box;
	seen := 0;	# a child of n's box come: generated boxes after it are ::after's
	for(l := kids; l != nil; l = tl l) {
		k := hd l;
		if(k.node == n && k.kind != Ktext) {
			if(seen)
				post = k :: post;
			else
				pre = k :: pre;
		} else if(sum != 0 && k.node == sum)
			pre = k :: pre;
		else {
			in = k :: in;
			seen = 1;
		}
	}
	if(ds.display == Style->Dnone) {
		# closed: only the summary and the element's own ::before and
		# ::after are shown (details-after, details-pseudo-elements-002)
		r := rev(post);
		for(; pre != nil; pre = tl pre)
			r = hd pre :: r;
		return r;
	}
	(kind, inl) := boxkind(ds);
	c := newbox(kind, inl, n, ds);
	# ::details-content::before and ::after, first and last in it
	if(b.c.dafter != nil && (gs := b.c.dafter[n]) != nil && (g := generated(b, n, gs)) != nil)
		in = g :: in;
	in = rev(in);
	if(b.c.dbefore != nil && (gs = b.c.dbefore[n]) != nil && (g = generated(b, n, gs)) != nil)
		in = g :: in;
	c.kids = fixkids(c, in);
	if(c.kind == Kblock && b.c.dfletter != nil && (fs := b.c.dfletter[n]) != nil)
		firstletter(c, fs);
	if(c.kind == Kblock && b.c.dfline != nil)
		c.fl = b.c.dfline[n];
	r := rev(post);
	r = c :: r;
	for(; pre != nil; pre = tl pre)
		r = hd pre :: r;
	return r;
}

# a scroll container's ::scroll-marker-group (Overflow 5 §3.2): a box
# beside it, before or after, holding the ::scroll-marker of each
# element in it that has one, in tree order (scroll-marker-001)
smgroupbox(b: ref B, n: int): ref Box
{
	gs := b.c.smgroup[n];
	if(gs == nil) {
		gs = style->anon(b.c.st[n], Style->Dblock);
		gs.contain |= Style->CTsize|Style->CTlayout;	# as style.b gives a styled one
	}
	(kind, inl) := boxkind(gs);
	g := newbox(kind, inl, n, gs);
	sst := b.c.st[n];
	kids := smkids(b, n, sst.position != Style->Pstatic || isfixedcb(sst), isfixedcb(sst), kind == Kflex || kind == Kgrid, nil);
	g.kids = fixkids(g, rev(kids));
	return g;
}

# the ::scroll-marker boxes of the elements in n, in tree order, onto
# kids (reversed): an element whose containing block is outside the
# scroll container (absolute with nothing positioned between, fixed
# with nothing holding fixed boxes) is not its, nor is anything in it,
# nor what is in a scroll container of its own (scroll-marker-005)
smkids(b: ref B, n, inabs, infix, blockify: int, kids: list of ref Box): list of ref Box
{
	for(m := b.d.nodes[n].first; m != 0; m = b.d.nodes[m].next) {
		if(b.d.nodes[m].kind != Dom->Element)
			continue;
		st := b.c.st[m];
		if(st == nil || st.display == Style->Dnone)
			continue;
		if(st.position == Style->Pabsolute && !inabs || st.position == Style->Pfixed && !infix)
			continue;
		if((ms := b.c.scrollmarker[m]) != nil) {
			if(blockify && (ms.display == Style->Dinline || ms.display == Style->Dinlineblock)) {
				# the group's items: blockified as its children are (scroll-marker-002)
				ms = ref *ms;
				ms.display = Style->Dblock;
			}
			if((mk := generated(b, m, ms)) != nil)
				kids = mk :: kids;
		}
		if(st.overflowx != Style->Ovisible && st.overflowx != Style->Oclip || st.overflowy != Style->Ovisible && st.overflowy != Style->Oclip)
			continue;	# a scroll container's own
		a := inabs || st.position != Style->Pstatic || isfixedcb(st);
		f := infix || isfixedcb(st);
		kids = smkids(b, m, a, f, blockify, kids);
	}
	return kids;
}

# An outside marker goes on the list item's first line (Lists 3 §3.1):
# when the item's first in-flow content is a block, the marker goes in
# the block that holds that line, as browsers place it, not on a line
# of its own above (li > p).  shiftmarkers puts it back at the item's
# own edge once laid out.
placemarker(kids: list of ref Box): list of ref Box
{
	if(kids == nil || (hd kids).kind != Kmarker || (hd kids).st.listinside)
		return kids;
	m := hd kids;
	for(l := tl kids; l != nil; l = tl l) {
		k := hd l;
		if(isoof(k) || k.kind == Ktext && isblankrun(k.text) && collapsible(k.st))
			continue;
		if(!isblocklevel(k))
			return kids;
		t := firstlinebox(k);
		if(t == nil)
			return kids;
		a := array[len t.kids + 1] of ref Box;
		a[0] = m;
		a[1:] = t.kids;
		t.kids = a;
		return tl kids;
	}
	return kids;
}

# the block container whose first line is the first line of k, a block
# in normal flow, if there is one; not inside a box with a formatting
# context of its own
firstlinebox(k: ref Box): ref Box
{
	if(k.kind != Kblock || k.inl || isoof(k) || k.st.overflowx != Style->Ovisible || k.st.overflowy != Style->Ovisible)
		return nil;
	for(i := 0; i < len k.kids; i++) {
		j := k.kids[i];
		if(isoof(j) || j.kind == Ktext && isblankrun(j.text) && collapsible(j.st))
			continue;
		if(isblocklevel(j))
			return firstlinebox(j);
		return k;
	}
	return nil;
}

# A line holding only an outside marker, in the anonymous block before
# a list item's first block (one placemarker could not take the marker
# into: a flex container, a box clipping its overflow), takes no room:
# the marker belongs on that block's first line.
markerline(b: ref Box, frags: array of ref Frag): int
{
	if(b.node != 0 || b.parent == nil || !islistitem(b.parent.st) || len frags == 0)
		return 0;
	nm := 0;
	for(i := 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind == Ftext && f.box != nil && f.box.kind == Ktext && isblankrun(f.text) && collapsible(f.box.st))
			continue;	# the item's blanks before its block (padding-left-applies-to-010)
		if(f.box == nil || f.box.kind != Kmarker || f.box.st.listinside)
			return 0;
		nm++;
	}
	return nm > 0 && nextblock(b) != nil;
}

# the in-flow block after b among its parent's children
nextblock(b: ref Box): ref Box
{
	p := b.parent;
	for(i := 0; i < len p.kids; i++)
		if(p.kids[i] == b) {
			for(j := i + 1; j < len p.kids; j++)
				if(!isoof(p.kids[j]) && isblocklevel(p.kids[j]))
					return p.kids[j];
			break;
		}
	return nil;
}

# A marker placemarker moved into a descendant is laid out at that
# block's edge; it belongs at its own list item's (the horizontal
# offsets of the blocks between them taken back).
shiftmarkers(b: ref Box)
{
	if(islistitem(b.st) && b.kind == Kblock && b.node != 0 && len b.kids > 0 &&
	   (a := b.kids[0]).node == 0 && a.lines != nil && len a.lines > 0 && a.lines[0].h == 0 &&
	   markerline(a, a.lines[0].frags)) {
		# a marker line of no height: the marker goes to the next
		# block's first baseline, or its top when it has none
		nb := nextblock(a);
		ln := a.lines[0];
		for(i := 0; i < len ln.frags; i++) {
			f := ln.frags[i];
			asc := f.base - f.y;
			(ok, by) := firstbaseline(nb);
			if(!ok) {
				by = asc;
				if(i == 0 && !b.st.dirrtl)
					for(j := 0; j < len ln.frags; j++)
						ln.frags[j].x -= a.x;	# no line to stand beside: outside the item's border, as Blink has it, whatever blanks went before (padding-left-applies-to-010)
			}
			dy := nb.y - a.y + by - f.base;
			f.y += dy;
			f.base += dy;
		}
	} else if(islistitem(b.st) && b.kind == Kblock && b.node != 0) {
		t := b;
		dx := 0;
		while(t.lines == nil) {
			nt: ref Box;
			for(i := 0; i < len t.kids; i++) {
				k := t.kids[i];
				if(!isoof(k) && isblocklevel(k)) {
					nt = k;
					break;
				}
			}
			if(nt == nil)
				break;
			t = nt;
			dx += t.x;
		}
		if(t != b && t.lines != nil && len t.lines > 0) {
			ln := t.lines[0];
			off := (b.bl + b.pl - dx) - (t.bl + t.pl);
			if(b.st.dirrtl)
				off = (b.w - b.br - b.pr - dx) - (t.w - t.br - t.pr);
			for(i := 0; i < len ln.frags; i++) {
				f := ln.frags[i];
				if(f.box != nil && f.box.kind == Kmarker && f.box.node == b.node)
					f.x += off;
			}
		}
	}
	for(i := 0; i < len b.kids; i++)
		shiftmarkers(b.kids[i]);	# (absolutely positioned boxes are among their parent's kids too)
}

# The ::first-line style that applies to the first line of the block
# container b: its own, or that of an ancestor whose first formatted
# line this is, b being the first in-flow block-level box all the way
# up (CSS 2.2 §5.12.1; first-line-selector-004).  Only the colour is
# honoured as yet: the line is laid out in the element's own font.
firstlinest(b: ref Box): ref St
{
	for(p := b; p != nil; p = p.parent) {
		if(p.fl != nil)
			return p.fl;
		if(p.inl || isoof(p) || p.parent == nil || p.parent.kind != Kblock && p.parent.kind != Kcell || !firstinflow(p))
			return nil;	# (not into a flex, grid or table container: grid-first-line-002)
	}
	return nil;
}

firstinflow(p: ref Box): int
{
	q := p.parent;
	for(i := 0; i < len q.kids; i++) {
		k := q.kids[i];
		if(isoof(k))
			continue;
		return k == p && isblocklevel(k) || k.kind == Ktext && k.text != nil && isblankrun(k.text) && i + 1 < len q.kids && q.kids[i+1] == p;
	}
	return 0;
}

# ::first-letter: the first letter of the block's first formatted
# line, with the punctuation around it, goes in a box of the
# pseudo-element's style (CSS 2.2 §5.12.2); the letter's own marks go
# with it.  Only a letter in one text run, after any punctuation in
# that run: punctuation alone before a letter in the next run is not
# gathered.
firstletter(box: ref Box, st: ref St)
{
	(p, i) := firsttext(box);
	if(p == nil)
		return;
	t := p.kids[i];
	s := t.text;
	n := len s;
	a := 0;
	while(a < n && iswhite(s[a]))
		a++;
	j := a;
	while(j < n && bidi->punct(s[j]))
		j++;
	if(j >= n && j > a) {
		# punctuation alone: the letter may follow in the next text, a
		# ::before's quote and then the element's text (first-letter-quote-002)
		(p2, i2) := textafter(box, t, array[1] of {* => 0});
		if(p2 == nil)
			return;
		t2 := p2.kids[i2];
		s2 := t2.text;
		if(len s2 == 0 || iswhite(s2[0]) || isspacesep(s2[0]) || bidi->punct(s2[0]))
			return;
		k := clusterend(s2, 0);
		while(k < len s2 && bidi->punct(s2[k]))
			k++;
		flsplit(p2, i2, 0, k, flst(st, box.st, t2.st));	# (the later one first: p and p2 may be one box)
		flsplit(p, i, a, n, flst(st, box.st, t.st));
		return;
	}
	if(j >= n || isspacesep(s[j]))
		return;	# punctuation alone, or a space where the letter would be: no first letter
	j = clusterend(s, j);
	while(j < n && bidi->punct(s[j]))
		j++;
	flsplit(p, i, a, j, flst(st, box.st, t.st));
}

# the ::first-letter style st of the block whose style is bst, for a
# letter in text styled ts: the pseudo-element is inside the element
# the text is in, so what it does not set itself is that one's
# (its colour: display-contents-first-letter-002)
flst(st, bst, ts: ref St): ref St
{
	if(ts == nil || ts == bst || st.color != bst.color || ts.color == bst.color)
		return st;
	s := ref *st;
	s.color = ts.color;
	return s;
}

# the text box p.kids[i] split, s[a:j] of it put in a ::first-letter box
flsplit(p: ref Box, i, a, j: int, st: ref St)
{
	t := p.kids[i];
	s := t.text;
	n := len s;
	ft := newbox(Ktext, 1, t.node, st);
	ft.text = s[a:j];
	fk := Kinline;
	finl := 1;
	if(st.float != Style->Fnone || st.display != Style->Dinline) {
		fk = Kblock;
		finl = 0;
	}
	fb := newbox(fk, finl, 0, st);
	fb.kids = array[] of {ft};
	pieces: list of ref Box;
	if(a > 0) {
		lead := newbox(Ktext, 1, t.node, t.st);
		lead.text = s[0:a];
		pieces = lead :: pieces;
	}
	pieces = fb :: pieces;
	if(j < n) {
		t.text = s[j:];
		pieces = t :: pieces;
	}
	np := len p.kids - 1;
	for(l := pieces; l != nil; l = tl l)
		np++;
	kids := array[np] of ref Box;
	kids[0:] = p.kids[0:i];
	m := i;
	for(l = rev(pieces); l != nil; l = tl l)
		kids[m++] = hd l;
	kids[m:] = p.kids[i+1:];
	p.kids = kids;
}

# the first text after t in firsttext's order, within the same line
textafter(box: ref Box, t: ref Box, seen: array of int): (ref Box, int)
{
	for(i := 0; i < len box.kids; i++) {
		k := box.kids[i];
		if(k.kind == Kmarker || isoof(k))
			continue;
		case k.kind {
		Ktext =>
			if(k == t) {
				seen[0] = 1;
				continue;
			}
			if(!seen[0])
				continue;
			all := 1;
			for(c := 0; c < len k.text; c++)
				if(!iswhite(k.text[c]))
					all = 0;
			if(all)
				return (nil, 0);	# white space between: no letter follows the punctuation
			return (box, i);
		Kinline =>
			(p, j) := textafter(k, t, seen);
			if(p != nil)
				return (p, j);
			continue;
		Kblock =>
			if(k.inl)
				return (nil, 0);
			return textafter(k, t, seen);
		}
		return (nil, 0);
	}
	return (nil, 0);
}

# where the grapheme cluster that begins at s[j] ends (UAX #29, as far
# as a first letter needs): the character, its marks, variation
# selectors and emoji modifiers, a regional indicator's pair (a flag:
# WPT's first-letter-flag-001 enlarged half of it), and what a
# zero-width joiner joins to it
clusterend(s: string, j: int): int
{
	n := len s;
	if(j >= n)
		return j;
	ri := isregional(s[j]);
	j++;
	if(ri && j < n && isregional(s[j]))
		j++;
	while(j < n) {
		c := s[j];
		if(clusterext(c))
			j++;	# a mark, a variation selector, a skin tone, a tag
		else if(c == 16r200D && j + 1 < n)
			j += 2;	# joined to what follows
		else
			break;
	}
	return j;
}

# a character that goes on the grapheme cluster before it (UAX #29's
# Extend and SpacingMark, Thai and Lao's SARA AM among them:
# text-overflow-012)
clusterext(c: int): int
{
	return bidi->joining(c) == Bidi->JT || spacingmark(c) || c >= 16rFE00 && c <= 16rFE0F || c >= 16rE0100 && c <= 16rE01EF ||
		   c >= 16r1F3FB && c <= 16r1F3FF || c >= 16rE0020 && c <= 16rE007F || c == 16r0E33 || c == 16r0EB3 || combining(c);
}

# a spacing combining mark (general category Mc, Unicode 15.1): part
# of the cluster it follows, as Tamil's vowel signs are (UAX #29's
# SpacingMark; word-break-min-content-006)
mctab := array[] of {
	16r903, 16r903, 16r93B, 16r93B, 16r93E, 16r940, 16r949, 16r94C, 16r94E, 16r94F, 16r982,
	16r983, 16r9BE, 16r9C0, 16r9C7, 16r9C8, 16r9CB, 16r9CC, 16r9D7, 16r9D7, 16rA03, 16rA03,
	16rA3E, 16rA40, 16rA83, 16rA83, 16rABE, 16rAC0, 16rAC9, 16rAC9, 16rACB, 16rACC, 16rB02,
	16rB03, 16rB3E, 16rB3E, 16rB40, 16rB40, 16rB47, 16rB48, 16rB4B, 16rB4C, 16rB57, 16rB57,
	16rBBE, 16rBBF, 16rBC1, 16rBC2, 16rBC6, 16rBC8, 16rBCA, 16rBCC, 16rBD7, 16rBD7, 16rC01,
	16rC03, 16rC41, 16rC44, 16rC82, 16rC83, 16rCBE, 16rCBE, 16rCC0, 16rCC4, 16rCC7, 16rCC8,
	16rCCA, 16rCCB, 16rCD5, 16rCD6, 16rCF3, 16rCF3, 16rD02, 16rD03, 16rD3E, 16rD40, 16rD46,
	16rD48, 16rD4A, 16rD4C, 16rD57, 16rD57, 16rD82, 16rD83, 16rDCF, 16rDD1, 16rDD8, 16rDDF,
	16rDF2, 16rDF3, 16rF3E, 16rF3F, 16rF7F, 16rF7F, 16r102B, 16r102C, 16r1031, 16r1031,
	16r1038, 16r1038, 16r103B, 16r103C, 16r1056, 16r1057, 16r1062, 16r1064, 16r1067, 16r106D,
	16r1083, 16r1084, 16r1087, 16r108C, 16r108F, 16r108F, 16r109A, 16r109C, 16r1715, 16r1715,
	16r1734, 16r1734, 16r17B6, 16r17B6, 16r17BE, 16r17C5, 16r17C7, 16r17C8, 16r1923, 16r1926,
	16r1929, 16r192B, 16r1930, 16r1931, 16r1933, 16r1938, 16r1A19, 16r1A1A, 16r1A55, 16r1A55,
	16r1A57, 16r1A57, 16r1A61, 16r1A61, 16r1A63, 16r1A64, 16r1A6D, 16r1A72, 16r1B04, 16r1B04,
	16r1B35, 16r1B35, 16r1B3B, 16r1B3B, 16r1B3D, 16r1B41, 16r1B43, 16r1B44, 16r1B82, 16r1B82,
	16r1BA1, 16r1BA1, 16r1BA6, 16r1BA7, 16r1BAA, 16r1BAA, 16r1BE7, 16r1BE7, 16r1BEA, 16r1BEC,
	16r1BEE, 16r1BEE, 16r1BF2, 16r1BF3, 16r1C24, 16r1C2B, 16r1C34, 16r1C35, 16r1CE1, 16r1CE1,
	16r1CF7, 16r1CF7, 16r302E, 16r302F, 16rA823, 16rA824, 16rA827, 16rA827, 16rA880, 16rA881,
	16rA8B4, 16rA8C3, 16rA952, 16rA953, 16rA983, 16rA983, 16rA9B4, 16rA9B5, 16rA9BA, 16rA9BB,
	16rA9BE, 16rA9C0, 16rAA2F, 16rAA30, 16rAA33, 16rAA34, 16rAA4D, 16rAA4D, 16rAA7B, 16rAA7B,
	16rAA7D, 16rAA7D, 16rAAEB, 16rAAEB, 16rAAEE, 16rAAEF, 16rAAF5, 16rAAF5, 16rABE3, 16rABE4,
	16rABE6, 16rABE7, 16rABE9, 16rABEA, 16rABEC, 16rABEC, 16r11000, 16r11000, 16r11002,
	16r11002, 16r11082, 16r11082, 16r110B0, 16r110B2, 16r110B7, 16r110B8, 16r1112C, 16r1112C,
	16r11145, 16r11146, 16r11182, 16r11182, 16r111B3, 16r111B5, 16r111BF, 16r111C0, 16r111CE,
	16r111CE, 16r1122C, 16r1122E, 16r11232, 16r11233, 16r11235, 16r11235, 16r112E0, 16r112E2,
	16r11302, 16r11303, 16r1133E, 16r1133F, 16r11341, 16r11344, 16r11347, 16r11348, 16r1134B,
	16r1134D, 16r11357, 16r11357, 16r11362, 16r11363, 16r11435, 16r11437, 16r11440, 16r11441,
	16r11445, 16r11445, 16r114B0, 16r114B2, 16r114B9, 16r114B9, 16r114BB, 16r114BE, 16r114C1,
	16r114C1, 16r115AF, 16r115B1, 16r115B8, 16r115BB, 16r115BE, 16r115BE, 16r11630, 16r11632,
	16r1163B, 16r1163C, 16r1163E, 16r1163E, 16r116AC, 16r116AC, 16r116AE, 16r116AF, 16r116B6,
	16r116B6, 16r11720, 16r11721, 16r11726, 16r11726, 16r1182C, 16r1182E, 16r11838, 16r11838,
	16r11930, 16r11935, 16r11937, 16r11938, 16r1193D, 16r1193D, 16r11940, 16r11940, 16r11942,
	16r11942, 16r119D1, 16r119D3, 16r119DC, 16r119DF, 16r119E4, 16r119E4, 16r11A39, 16r11A39,
	16r11A57, 16r11A58, 16r11A97, 16r11A97, 16r11C2F, 16r11C2F, 16r11C3E, 16r11C3E, 16r11CA9,
	16r11CA9, 16r11CB1, 16r11CB1, 16r11CB4, 16r11CB4, 16r11D8A, 16r11D8E, 16r11D93, 16r11D94,
	16r11D96, 16r11D96, 16r11EF5, 16r11EF6, 16r11F03, 16r11F03, 16r11F34, 16r11F35, 16r11F3E,
	16r11F3F, 16r11F41, 16r11F41, 16r16F51, 16r16F87, 16r16FF0, 16r16FF1, 16r1D165, 16r1D166,
	16r1D16D, 16r1D172
};

spacingmark(c: int): int
{
	if(c < 16r900)
		return 0;
	lo := 0;
	hi := len mctab / 2;
	while(lo < hi) {
		m := (lo + hi) / 2;
		if(c < mctab[2*m])
			hi = m;
		else if(c > mctab[2*m+1])
			lo = m + 1;
		else
			return 1;
	}
	return 0;
}

isregional(c: int): int
{
	return c >= 16r1F1E6 && c <= 16r1F1FF;
}

# a space separator that is a break opportunity and hangs at a line's
# end: the ideographic space, the ogham space mark, the en and em
# spaces and their kin (not the no-break ones)
hangsp(c: int): int
{
	return c == 16r3000 || c == 16r1680 || c >= 16r2000 && c <= 16r200A && c != 16r2007 || c == 16r205F;	# (the figure space is glue)
}

# whether a word comes before the line's forced end, past spaces and
# the edges of boxes: other space separators followed by one do not
# all hang (hyphens-auto-004; trailing-other-space-separators-001)
wordafter(il: list of ref Item): int
{
	for(; il != nil; il = tl il) {
		it := hd il;
		case it.kind {
		Iword =>
			if(!allglue(it.text))
				return 1;	# (glue hangs as they do)
		Iatomic =>
			return 1;
		Ispace or Iopen or Iclose =>
			;
		* =>
			return 0;
		}
	}
	return 0;
}

# whether the line ends in collapsible spaces after its content, with
# no other space separator among them: those already hang where they
# are (trailing-ideographic-space-005)
# after a zero-width space, what the line must hold to keep the
# preserved spaces and word that follow on it: a break at the zero
# width space puts them on the next line, where Chrome puts them
# (letter-spacing-201); 0 when no word follows
zwahead(il: list of ref Item): real
{
	w := 0.0;
	for(; il != nil; il = tl il) {
		it := hd il;
		case it.kind {
		Ispace =>
			if(it.text != " " && it.text != "\t" || collapsible(it.box.st))
				return 0.0;
			w += it.w;
		Iword =>
			return w + it.w;
		Iopen or Iclose =>
			w += it.w;	# an inline's edges between them
		* =>
			return 0.0;
		}
	}
	return 0.0;
}

afterspace(ln: ref Ln): int
{
	sp := 0;
	for(fl := ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(f.kind == Fspan)
			continue;
		if(f.kind == Ftext && f.text == " " && f.box != nil && collapsible(f.box.st)) {
			sp = 1;
			continue;
		}
		return sp && !(f.kind == Ftext && hangsep(f.text));
	}
	return 0;
}

hangsep(t: string): int
{
	return len t == 1 && hangsp(t[0]);
}

# whether other space separators hang at a line's end under st: not
# where they are preserved and the text does not wrap (pre), nor under
# break-spaces (trailing-other-space-separators-001's reference)
hangable(st: ref St): int
{
	return st.whitespace != Style->Wbreakspaces && st.whitespace != Style->Wpre;
}

# glue at the end of a word (the figure space, the narrow no-break
# space): not a break opportunity, but at a line's end it hangs as
# the other space separators do (Text 3 §4.1.3;
# trailing-other-space-separators-001)
isglue(c: int): int
{
	return c == 16r2007 || c == 16r202F;
}

allglue(t: string): int
{
	for(i := 0; i < len t; i++)
		if(!isglue(t[i]))
			return 0;
	return len t > 0;
}

# the width of the glue that ends the word at il's head when the word
# ends its line: nothing but spaces, edges and more glue before a
# forced break or the end
gluetail(il: list of ref Item): real
{
	it := hd il;
	n := len it.text;
	if(n == 0 || !isglue(it.text[n-1]) || !hangable(it.box.st))
		return 0.0;
	for(nl := tl il; nl != nil; nl = tl nl) {
		x := hd nl;
		case x.kind {
		Iopen or Iclose or Ifloat or Iabs =>
			;
		Ispace =>
			if(x.text != " " && !hangsep(x.text))
				return 0.0;
		Iword =>
			if(!allglue(x.text))
				return 0.0;
		Ibreak =>
			nl = nil;
			break;
		* =>
			return 0.0;
		}
		if(nl == nil)
			break;
	}
	k := n;
	while(k > 0 && isglue(it.text[k-1]))
		k--;
	if(k == 0)
		return it.w;
	if(it.face == nil)
		return 0.0;
	return it.w - partwidth(it, 0, k);
}

# a space separator (General_Category Zs) other than the ASCII space
isspacesep(c: int): int
{
	return c == 16rA0 || c == 16r1680 || c >= 16r2000 && c <= 16r200A || c == 16r202F || c == 16r205F || c == 16r3000;
}

# the first text box of a block's first formatted line (its parent
# and index): through inline boxes and into a first block child, past
# markers and out-of-flow boxes; nil at a line break or an atomic box
firsttext(box: ref Box): (ref Box, int)
{
	for(i := 0; i < len box.kids; i++) {
		k := box.kids[i];
		if(k.kind == Kmarker || isoof(k))
			continue;
		case k.kind {
		Ktext =>
			all := 1;
			for(c := 0; c < len k.text; c++)
				if(!iswhite(k.text[c]))
					all = 0;
			if(all)
				continue;
			return (box, i);
		Kinline =>
			(p, j) := firsttext(k);
			if(p != nil)
				return (p, j);
			continue;	# an empty inline box
		Kblock =>
			if(k.inl)
				return (nil, 0);
			return firsttext(k);
		}
		return (nil, 0);
	}
	return (nil, 0);
}

children(b: ref B, n: int, st: ref St): list of ref Box
{
	r: list of ref Box;
	c := b.d.nodes[n].first;
	if(b.f != nil)
		c = b.f.first[n];
	if(reuse != nil)
		reusekids(b, n, c);
	for(; c != 0; c = nextkid(b, c)) {
		cn := b.d.nodes[c];
		case cn.kind {
		Dom->Text =>
			t := newbox(Ktext, 1, c, st);
			t.text = cn.text;
			r = t :: r;
		Dom->Element =>
			for(l := element(b, c); l != nil; l = tl l)
				r = hd l :: r;
		}
	}
	return runins(st, rev(r));
}

# a run-in's boxes as an inline box's: the anonymous blocks round its
# inline content opened, an anonymous table made an inline one; none
# when a block is left
runinkids(a: array of ref Box): (int, list of ref Box)
{
	r: list of ref Box;
	for(i := len a - 1; i >= 0; i--) {
		k := a[i];
		if(k.node == 0 && k.kind == Kblock && !k.inl) {
			(ok, l) := runinkids(k.kids);
			if(!ok)
				return (0, nil);
			for(l = rev(l); l != nil; l = tl l)
				r = hd l :: r;
			continue;
		}
		if(k.node == 0 && k.kind == Ktable && !k.inl) {
			k = ref *k;
			k.inl = 1;
		} else if(isblocklevel(k))
			return (0, nil);
		r = k :: r;
	}
	return (1, r);
}

# A run-in box with no block in it, followed by a block box (floats,
# absolutely positioned boxes and white space between), becomes the
# first inline box of that block; any other is a block (CSS 2.1 §9.2.3)
runins(st: ref St, kids: list of ref Box): list of ref Box
{
	case st.display {
	Style->Dblock or Style->Dflowroot or Style->Dlistitem or Style->Dinlineblock or Style->Dtablecell or Style->Dtablecaption =>
		;
	* =>
		return kids;
	}
	any := 0;
	for(l := kids; l != nil; l = tl l)
		if((hd l).kind == Kblock && (hd l).st.runin)
			any = 1;
	if(!any)
		return kids;
	a := toarray(kids);
	for(i := 0; i < len a; i++) {
		k := a[i];
		if(k == nil || k.kind != Kblock || !k.st.runin || isoof(k) || k.inl || k.node == 0)
			continue;
		# (an anonymous table its table parts made is an inline table,
		# as in an inline box: CSS 2.1 §17.2.1)
		(ok, rk) := runinkids(k.kids);
		if(!ok)
			continue;
		j: int;
		j = i + 1;
		while(j < len a && a[j] != nil && (isoof(a[j]) || blankrun(a[j] :: nil, 1) || a[j].kind == Ktext && len a[j].text == 0))
			j++;
		if(j >= len a || a[j] == nil)
			continue;
		t := a[j];
		if(t.kind != Kblock || t.inl || t.st.runin || t.st.display != Style->Dblock && t.st.display != Style->Dlistitem || isoof(t))
			continue;
		ri := ref *k;
		ri.kind = Kinline;
		ri.inl = 1;
		ri.st = ref *k.st;
		ri.st.display = Style->Dinline;
		ri.st.runin = 0;
		ri.kids = toarray(rk);
		nt := ref *t;
		if(k.st.clear != Style->Cnone) {
			# a run-in's clear is its line's: the block it runs into clears
			nt.st = ref *t.st;
			nt.st.clear |= k.st.clear;
		}
		tk: list of ref Box;
		for(m := len t.kids - 1; m >= 1; m--)
			tk = t.kids[m] :: tk;
		if(len t.kids > 0 && t.kids[0].kind == Kmarker)
			tk = t.kids[0] :: ri :: tk;	# after a list item's marker
		else if(len t.kids > 0)
			tk = ri :: t.kids[0] :: tk;
		else
			tk = ri :: nil;
		nt.kids = fixkids(nt, tk);
		a[j] = nt;
		a[i] = nil;
	}
	r: list of ref Box;
	for(i = len a - 1; i >= 0; i--)
		if(a[i] != nil)
			r = a[i] :: r;
	return r;
}

nextkid(b: ref B, c: int): int
{
	if(b.f != nil)
		return b.f.next[c];
	return b.d.nodes[c].next;
}

# whether an inline box has a margin, border or padding on its left
# (or right) side
inlineedge(st: ref St, right: int): int
{
	if(right)
		return st.br != 0 || nonzero(st.pr) || nonzero(st.mr);
	return st.bl != 0 || nonzero(st.pl) || nonzero(st.ml);
}

nonzero(l: Style->Len): int
{
	return l.kind != Style->Lauto && (l.px != 0.0 || l.pct != 0.0 || l.e != nil);
}

splitinline(box: ref Box, kids: list of ref Box): list of ref Box
{
	r: list of ref Box;
	run: list of ref Box;
	pieces: list of ref Box;
	# the first piece takes the box's start edges and the last its end
	# edges, and is made where they have any though nothing is in it: a
	# line of their own (block-in-inline-insert-002a: the end border
	# after the last block, alone on its line).  An empty piece with no
	# edges is no line (outside-marker-alignment-with-block-content).
	(sedge, eedge) := (inlineedge(box.st, box.st.dirrtl), inlineedge(box.st, !box.st.dirrtl));
	for(; kids != nil; kids = tl kids) {
		k := hd kids;
		if(isblocklevel(k)) {
			if(run != nil || pieces == nil && sedge) {
				p := ref *box;
				p.kids = toarray(rev(run));
				r = p :: r;
				pieces = p :: pieces;
				run = nil;
			}
			if(box.st.filter != nil || box.st.opacity < 1.0) {
				# the inline's group effects take in the block it holds
				# (block-in-inline-float-in-layer-001): the block's own,
				# then the inline's
				k.st = ref *k.st;
				k.st.opacity *= box.st.opacity;
				if(box.st.filter != nil) {
					f := array[len k.st.filter + len box.st.filter] of Style->Filt;
					f[0:] = k.st.filter;
					f[len k.st.filter:] = box.st.filter;
					k.st.filter = f;
				}
			}
			if(box.st.decoration != 0 && !isoof(k) && !quirktable(k)) {
				# the inline's decorations go on into the block in it
				# (Text Decoration 3 §2): out of the inline's box tree
				# here, the block carries them
				k.st = ref *k.st;
				if(k.st.decoration == 0)
					k.st.decorationcolor = box.st.decorationcolor;
				k.st.decoration |= box.st.decoration;
			}
			if(box.st.position == Style->Prelative && !isoof(k) && (moves(box.st) || !box.st.zauto)) {
				# the inline's offset moves the block in it too (CSS 2.2
				# §9.4.3; position-relative-001): an anonymous block
				# between them, offset as the inline is
				a := anonblock(box, k :: nil);
				a.st = ref *a.st;
				a.st.position = Style->Prelative;
				(a.st.top, a.st.right, a.st.bottom, a.st.left) = (box.st.top, box.st.right, box.st.bottom, box.st.left);
				(a.st.z, a.st.zauto) = (box.st.z, box.st.zauto);	# and stacked as it is (zindex-affects-block-in-inline)
				k = a;
			}
			# its absolutely positioned descendants' containing block is
			# the inline's (CSS 2.2 §10.1; position-absolute-dynamic-
			# relayout-005), the innermost positioned one's
			if(isabscb(box) && k.icbsplit == nil)
				k.icbsplit = box;
			r = k :: r;
		} else
			run = k :: run;
	}
	if(run != nil || eedge) {
		p := ref *box;
		p.kids = toarray(rev(run));
		r = p :: r;
		pieces = p :: pieces;
	}
	# the box's start edges belong to its first piece and its end
	# edges to its last (§9.2.1.1, as for the fragments of one box
	# across lines; margin-right-114)
	if(pieces != nil && tl pieces != nil) {
		last := hd pieces;
		for(pl := pieces; pl != nil; pl = tl pl) {
			p := hd pl;
			p.st = ref *p.st;
			# (start and end are right and left in right-to-left text:
			# block-in-inline-empty-002)
			if(p != last && !p.st.dirrtl || tl pl != nil && p.st.dirrtl) {
				p.st.mr = p.st.pr = Style->Len(Style->Lpx, 0.0, 0.0, nil);
				p.st.br = 0;
			}
			if(tl pl != nil && !p.st.dirrtl || p != last && p.st.dirrtl) {
				p.st.ml = p.st.pl = Style->Len(Style->Lpx, 0.0, 0.0, nil);
				p.st.bl = 0;
			}
		}
	}
	return rev(r);
}

# Children of a block container are all block-level or all inline-level:
# runs of inline-level boxes beside blocks go in anonymous blocks, and
# runs of nothing but collapsible white space are dropped.
fixkids(box: ref Box, kids: list of ref Box): array of ref Box
{
	if(box.kind == Kinline)
		return toarray(orphans(box, kids));	# cells in an inline box: an inline table
	# anonymous table objects (CSS 2.2 §17.2.1)
	if(box.kind == Ktable)
		return toarray(tablekids(box, kids));
	if(isrowgroup(box))
		return toarray(wrapruns(box, kids, isrow, Krow, Style->Dtablerow));
	if(box.kind == Krow)
		return toarray(wrapruns(box, kids, iscell, Kcell, Style->Dtablecell));
	if(iscolumn(box))
		return toarray(kids);	# a column group's columns are at home
	if(box.kind == Kgrid)
		for(sl := kids; sl != nil; sl = tl sl)
			subgridstretch(box, hd sl);
	kids = orphans(box, kids);
	nblock := 0;
	ninline := 0;
	for(l := kids; l != nil; l = tl l)
		if(isblocklevel(hd l))
			nblock++;
		else if(!isoof(hd l))
			ninline++;
	# flex and grid items are blockified already; their text is wrapped
	if(nblock == 0 && box.kind != Kflex && box.kind != Kgrid)
		return toarray(kids);
	if(ninline == 0)
		return toarray(kids);
	# out-of-flow boxes go with an inline run they sit in, else stand
	# alone; in a flex or grid container one ends the run, so the text
	# either side is two items (anonymous-flex-item-004)
	items := box.kind == Kflex || box.kind == Kgrid;
	r: list of ref Box;
	run: list of ref Box;
	for(l = kids; l != nil; l = tl l) {
		k := hd l;
		if(isblocklevel(k) || isoof(k) && (run == nil || items)) {
			r = flushrun(box, run, r);
			run = nil;
			r = k :: r;
		} else
			run = k :: run;
	}
	r = flushrun(box, run, r);
	return toarray(rev(r));
}

isrow(k: ref Box): int
{
	return k.kind == Krow;
}

iscell(k: ref Box): int
{
	return k.kind == Kcell;
}

# a table's own children: row groups, rows, captions, columns
istablepart(k: ref Box): int
{
	return k.kind == Krow || isrowgroup(k) || iscolumn(k) || k.st.display == Style->Dtablecaption;
}

# Runs of children that are not what the parent holds (rows in a row
# group, cells in a row) go in an anonymous box that is; runs of
# nothing but white space go.
wrapruns(parent: ref Box, kids: list of ref Box, ok: ref fn(k: ref Box): int, kind, display: int): list of ref Box
{
	r: list of ref Box;
	run: list of ref Box;
	for(l := kids; l != nil; l = tl l) {
		k := hd l;
		if(ok(k)) {
			r = flushwrap(parent, run, r, kind, display);
			run = nil;
			r = k :: r;
		} else
			run = k :: run;
	}
	r = flushwrap(parent, run, r, kind, display);
	return rev(r);
}

flushwrap(parent: ref Box, run, r: list of ref Box, kind, display: int): list of ref Box
{
	if(run == nil)
		return r;
	kids := rev(run);
	if(blankrun(run, 0)) {
		# absolutely positioned boxes stand where they are (a positioned
		# row group is a block among the table's children); floats are
		# wrapped like any other content, as browsers do
		fl: list of ref Box;
		for(l := kids; l != nil; l = tl l)
			if(isfloat(hd l))
				fl = hd l :: fl;
			else if(isoof(hd l))
				r = hd l :: r;
		if(fl == nil)
			return r;
		kids = rev(fl);
	}
	a := newbox(kind, 0, 0, style->anon(parent.st, display));
	case kind {
	Krow =>
		kids = wrapruns(a, kids, iscell, Kcell, Style->Dtablecell);
	Kcell =>
		a.kids = fixkids(a, kids);
		return a :: r;
	}
	a.kids = toarray(kids);
	return a :: r;
}

tablekids(t: ref Box, kids: list of ref Box): list of ref Box
{
	r: list of ref Box;
	run: list of ref Box;
	for(l := kids; l != nil; l = tl l) {
		k := hd l;
		if(istablepart(k)) {
			r = flushwrap(t, run, r, Krow, Style->Dtablerow);
			run = nil;
			r = k :: r;
		} else
			run = k :: run;
	}
	r = flushwrap(t, run, r, Krow, Style->Dtablerow);
	return rev(r);
}

# Rows, cells and row groups outside a table get an anonymous one.
orphans(parent: ref Box, kids: list of ref Box): list of ref Box
{
	any := 0;
	for(l := kids; l != nil; l = tl l)
		if(isinternal(hd l))
			any = 1;
	if(!any)
		return kids;
	r: list of ref Box;
	run: list of ref Box;
	for(l = kids; l != nil; l = tl l) {
		k := hd l;
		if(isinternal(k) || run != nil && k.kind == Ktext && blankrun(k :: nil, 0))
			run = k :: run;
		else {
			r = flushtable(parent, run, r);
			run = nil;
			r = k :: r;
		}
	}
	r = flushtable(parent, run, r);
	return rev(r);
}

isinternal(k: ref Box): int
{
	return k.kind == Krow || k.kind == Kcell || isrowgroup(k) || iscolumn(k) ||
		k.kind != Ktext && k.st.display == Style->Dtablecaption;
}

flushtable(parent: ref Box, run, r: list of ref Box): list of ref Box
{
	# white space after its last part is the parent's, not the table's
	# (table-anonymous-objects-167)
	trail: list of ref Box;
	while(run != nil && (hd run).kind == Ktext) {
		trail = hd run :: trail;
		run = tl run;
	}
	if(run == nil)
		return r;
	# in an inline box the anonymous table is an inline table (§17.2.1)
	inl := parent.kind == Kinline;
	d := Style->Dtable;
	if(inl)
		d = Style->Dinlinetable;
	t := newbox(Ktable, inl, 0, style->anon(parent.st, d));
	# cells straight in the table: tablekids wraps them in a row
	t.kids = toarray(tablekids(t, rev(run)));
	r = t :: r;
	for(; trail != nil; trail = tl trail)
		r = hd trail :: r;
	return r;
}

# end an inline run: wrapped in an anonymous block, unless it is only
# collapsible white space (and out-of-flow boxes, which stand alone).
# In a flex or grid container a run of white space is no item even
# preserved (Flexbox §4, Grid §6.1): a shiki code block is a grid of
# lines with a newline between each, and every other row was empty
flushrun(box: ref Box, run, r: list of ref Box): list of ref Box
{
	if(run == nil)
		return r;
	if(!blankrun(run, box.kind != Kflex && box.kind != Kgrid))
		return anonblock(box, rev(run)) :: r;
	for(l := rev(run); l != nil; l = tl l)
		if(isoof(hd l))
			r = hd l :: r;
	return r;
}

# a relative position's insets that move the box
moves(st: ref St): int
{
	return st.top.kind != Style->Lauto || st.right.kind != Style->Lauto ||
		st.bottom.kind != Style->Lauto || st.left.kind != Style->Lauto;
}

anonblock(parent: ref Box, kids: list of ref Box): ref Box
{
	a := newbox(Kblock, 0, 0, style->anon(parent.st, Style->Dblock));
	a.kids = toarray(kids);
	return a;
}

# nothing but white space (and out-of-flow boxes): preserved white
# space is content in a block (pre), never between the parts of a
# table, where such text generates no box (CSS 2.2 §17.2.1)
blankrun(l: list of ref Box, pre: int): int
{
	for(; l != nil; l = tl l) {
		k := hd l;
		if(isoof(k))
			continue;
		if(k.kind != Ktext)
			return 0;
		if(pre)
			case k.st.whitespace {
			Style->Wpre or Style->Wprewrap or Style->Wbreakspaces =>
				return 0;
			}
		for(i := 0; i < len k.text; i++)
			if(!iswhite(k.text[i]))
				return 0;
	}
	return 1;
}

iswhite(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

# ::before and ::after: an inline box (or a block, per its display) holding
# the generated content.
generated(b: ref B, n: int, st: ref St): ref Box
{
	if(st.display == Style->Dtablecolumn || st.display == Style->Dtablecolumngroup)
		return nil;	# a column shows no content (before-content-display-012)
	(kind, inl) := boxkind(st);
	g: ref Box;
	if(st.display == Style->Dcontents)
		g = newbox(Kinline, 1, n, style->anon(st, Style->Dinline));	# no box of its own: its content in the line, its borders none (display-contents-dynamic-before-after-001)
	else
		g = newbox(kind, inl, n, st);
	# A pseudo-element is the element's first (or last) child for
	# counters: one it creates afresh is in scope for the children that
	# follow it (content-021), one it nests inside an ancestor's is its
	# own (counters-scope-001).
	pid := -(2*n);
	if(st != b.c.before[n])
		pid = -(2*n + 1);
	li := st.display == Style->Dlistitem;
	ctrprops(b, pid, st, islistitem(st));
	kids: list of ref Box;
	if(li)
		kids = marker(b, n, st, 1) :: kids;
	# its text, with each url() an image: a replaced inline box
	v := st.content;
	s0 := 0;
	for(i := 0; i <= len v; i++) {
		if(i < len v && v[i].kind != Css->Kurl)
			continue;
		if((txt := contentof(b, n, st, v[s0:i])) != "") {
			t := newbox(Ktext, 1, n, st);
			t.text = txt;
			kids = t :: kids;
		}
		if(i < len v) {
			r := newbox(Kreplaced, 1, n, style->anon(st, Style->Dinline));
			r.url = v[i].s;
			kids = r :: kids;
		}
		s0 = i + 1;
	}
	b.counters = ctrleave(b.counters, pid);
	g.kids = fixkids(g, rev(kids));	# a table's text goes in an anonymous row and cell, as an element's would
	return g;
}

# counter-reset, counter-increment and counter-set on an element or
# pseudo-element, in that order (CSS Lists 3 §4.4); a list item counts
# itself in list-item unless its counter-increment names it, and an
# li's value attribute sets it.  A counter named by an increment or set
# that no reset put in scope is created here at 0.
ctrprops(b: ref B, n: int, st: ref St, li: int)
{
	v := st.counterreset;
	for(i := 0; i < len v; i++)
		if(v[i].kind == Css->Kident) {
			x := 0;
			if(i+1 < len v && v[i+1].kind == Css->Knumber)
				x = int v[i+1].n;
			instantiate(b, n, v[i].s, x, 0);
		} else if(v[i].kind == Css->Kfunction && v[i].s == "reversed" && len v[i].kids > 0 && v[i].kids[0].kind == Css->Kident) {
			# reversed(name [value]) (Lists 3 §4.2): counting down; with no
			# value, from what its scope's increments add up to
			nm := v[i].kids[0].s;
			x := 0;
			given := 0;
			for(k := 1; k < len v[i].kids; k++)
				if(v[i].kids[k].kind == Css->Knumber) {
					x = int v[i].kids[k].n;
					given = 1;
				}
			if(!given && i+1 < len v && v[i+1].kind == Css->Knumber) {
				x = int v[i+1].n;
				given = 1;
			}
			if(!given) {
				el := n;
				if(el < 0)
					el = (-el) / 2;	# a pseudo-element: its element's subtree
				x = reversedinit(b, el, nm, ctrnests(b, n, nm));
			}
			instantiate(b, n, nm, x, 1);
		}
	v = st.counterincrement;
	if(li && !ctrnamed(v, "list-item")) {
		c := ctrfind(b, n, "list-item");
		if(c.rev)
			c.val = ctradd(c.val, -1);
		else
			c.val = ctradd(c.val, 1);
	}
	for(i = 0; i < len v; i++)
		if(v[i].kind == Css->Kident) {
			x := 1;
			if(i+1 < len v && v[i+1].kind == Css->Knumber)
				x = int v[i+1].n;
			ctrincr(b, n, v[i].s, x);
		}
	if(li && n > 0 && (s := b.d.attr(n, "value")) != nil)
		ctrset(b, n, "list-item", int s);	# (a pseudo-element, numbered below zero, has no attributes)
	v = st.counterset;
	for(i = 0; i < len v; i++)
		if(v[i].kind == Css->Kident) {
			x := 0;
			if(i+1 < len v && v[i+1].kind == Css->Knumber)
				x = int v[i+1].n;
			ctrset(b, n, v[i].s, x);
		}
}

ctrnamed(v: array of ref Tok, nm: string): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Css->Kident && v[i].s == nm)
			return 1;
	return 0;
}

ctrfind(b: ref B, n: int, nm: string): ref Ctr
{
	for(l := b.counters; l != nil; l = tl l)
		if((hd l).name == nm)
			return hd l;
	c := ref Ctr(nm, 0, 0, n, 0);
	b.counters = c :: b.counters;
	return c;
}

# Would a counter nm that n instantiates nest inside an ancestor's, its
# scope the subtree alone?
ctrnests(b: ref B, n: int, nm: string): int
{
	for(l := b.counters; l != nil; l = tl l)
		if((hd l).name == nm) {
			o := (hd l).origin;
			return !(o == n || o != 0 && parentof(b, o) == parentof(b, n));
		}
	return 0;
}

# A new counter replaces one of its name that the element itself or a
# previous sibling instantiated, and nests inside one an ancestor did
# (Lists 3 §4.4.2).
instantiate(b: ref B, n: int, nm: string, x, rev: int)
{
	nested := 0;
	for(l := b.counters; l != nil; l = tl l)
		if((hd l).name == nm) {
			o := (hd l).origin;
			if(o == n || o != 0 && parentof(b, o) == parentof(b, n))
				b.counters = ctrremove(b.counters, hd l);
			else
				nested = 1;	# an ancestor's: this one is for the subtree (counters-001)
			break;
		}
	b.counters = ref Ctr(nm, x, rev, n, nested) :: b.counters;
}

# the parent of a counter's originating element; a pseudo-element,
# numbered -(2n) for ::before and -(2n+1) for ::after, is a child of n
parentof(b: ref B, o: int): int
{
	if(o < 0)
		return (-o) / 2;
	# with shadow trees, the flat tree's parent, a slot's its own: what
	# a slot shows is among the slot's siblings for counters
	# (counter-slot-order-scoping)
	if((f := b.f) != nil && o < len f.parent && (p := f.parent[o]) != 0) {
		while(f.parent[p] != 0 && b.d.nodes[p].kind == Dom->Element && b.d.nodes[p].name == "slot")
			p = f.parent[p];
		return p;
	}
	return b.d.nodes[o].parent;
}

# what an element leaves its following siblings: its own list without
# the counters it nested inside an ancestor's
ctrleave(l: list of ref Ctr, n: int): list of ref Ctr
{
	for(x := l; x != nil; x = tl x)
		if((hd x).origin == n && (hd x).nested)
			l = ctrremove(l, hd x);
	return l;
}

ctrremove(l: list of ref Ctr, c: ref Ctr): list of ref Ctr
{
	r, o: list of ref Ctr;
	for(; l != nil; l = tl l)
		if(hd l != c)
			r = hd l :: r;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

# A reversed counter's initial value when none is given: the magnitudes
# of the increments in its scope (the element's subtree, then its
# following siblings' subtrees, up to and including the first element
# that sets it) plus what it is set to there, or else plus the last
# increment, so that it counts down to that.  An inner reset of the
# same name starts another counter: its subtree is skipped.
Rv: adt {
	sum:	int;	# the increments negated, and the first set value
	last:	int;	# the last increment negated that was not 0
	found:	int;	# a set ended the scan
};

reversedinit(b: ref B, n: int, nm: string, subtree: int): int
{
	rv := ref Rv(0, 0, 0);
	# the element itself is in the scope: its own increment counts
	# (counter-reset-reversed-list-item, -not-list-item)
	if((st := b.c.st[n]) != nil)
		revprops(b, n, st, nm, rv, 1);
	if(!rv.found && (bs := b.c.before[n]) != nil)
		revprops(b, n, bs, nm, rv, 0);
	for(k := b.d.nodes[n].first; k != 0 && !rv.found; k = b.d.nodes[k].next)
		revscan(b, k, nm, rv);
	if(!rv.found && (as := b.c.after[n]) != nil)
		revprops(b, n, as, nm, rv, 0);
	# the following siblings, until one instantiates the counter afresh;
	# none when the counter nests in an ancestor's (instantiate)
	if(subtree)
		return rv.sum + rv.last;
	for(k = b.d.nodes[n].next; k != 0 && !rv.found; k = b.d.nodes[k].next) {
		if(b.d.nodes[k].kind == Dom->Element && b.c.st[k] != nil && resetsctr(b.c.st[k].counterreset, nm))
			break;
		revscan(b, k, nm, rv);
	}
	return rv.sum + rv.last;
}

revscan(b: ref B, m: int, nm: string, rv: ref Rv)
{
	if(b.d.nodes[m].kind != Dom->Element)
		return;
	st := b.c.st[m];
	if(st == nil || st.display == Style->Dnone)
		return;
	if(resetsctr(st.counterreset, nm))
		return;
	# the element, then its ::before, its children, its ::after: tree order
	revprops(b, m, st, nm, rv, 1);
	if(rv.found)
		return;
	if((bs := b.c.before[m]) != nil)
		revprops(b, m, bs, nm, rv, 0);
	if(rv.found)
		return;
	for(k := b.d.nodes[m].first; k != 0 && !rv.found; k = b.d.nodes[k].next)
		revscan(b, k, nm, rv);
	if(!rv.found && (as := b.c.after[m]) != nil)
		revprops(b, m, as, nm, rv, 0);
}

revprops(b: ref B, m: int, st: ref St, nm: string, rv: ref Rv, el: int)
{
	v := st.counterincrement;
	inc := 0;
	any := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind == Css->Kident && v[i].s == nm) {
			inc = 1;
			if(i+1 < len v && v[i+1].kind == Css->Knumber)
				inc = int v[i+1].n;
			any = 1;
		}
	if(!any && el && nm == "list-item" && islistitem(st)) {
		inc = -1;
		any = 1;
	}
	if(any && inc != 0)
		rv.last = -inc;
	# a set ends it: its value counts, the element's increment does not
	if(el && nm == "list-item" && islistitem(st) && (s := b.d.attr(m, "value")) != nil) {
		rv.found = 1;
		rv.sum += int s;
		return;
	}
	v = st.counterset;
	for(i = 0; i < len v; i++)
		if(v[i].kind == Css->Kident && v[i].s == nm) {
			rv.found = 1;
			if(i+1 < len v && v[i+1].kind == Css->Knumber)
				rv.sum += int v[i+1].n;
			return;
		}
	if(any)
		rv.sum -= inc;
}

resetsctr(v: array of ref Tok, nm: string): int
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Css->Kident && v[i].s == nm)
			return 1;
		if(v[i].kind == Css->Kfunction && v[i].s == "reversed" && len v[i].kids > 0 && v[i].kids[0].kind == Css->Kident && v[i].kids[0].s == nm)
			return 1;
	}
	return 0;
}

ctrincr(b: ref B, n: int, nm: string, d: int)
{
	c := ctrfind(b, n, nm);
	c.val = ctradd(c.val, d);
}

# an increment that would take a counter past an int's ends is not
# made, as Chromium has it (counter-reset-increment-overflow-underflow)
ctradd(a, d: int): int
{
	r := big a + big d;
	if(r > big 16r7FFFFFFF || r < -big 16r7FFFFFFF - big 1)
		return a;
	return int r;
}

ctrset(b: ref B, n: int, nm: string, x: int)
{
	c := ctrfind(b, n, nm);
	c.val = x;
}

# The text of a content property.
content(b: ref B, n: int, st: ref St): string
{
	return contentof(b, n, st, st.content);
}

contentof(b: ref B, n: int, st: ref St, v: array of ref Css->Tok): string
{
	s := "";
	for(i := 0; i < len v; i++) {
		t := v[i];
		case t.kind {
		Css->Kstring =>
			s += t.s;
		Css->Kfunction =>
			# (the arguments without the white space between them:
			# counter( chapter ), counters-006)
			nk := 0;
			for(ka := 0; ka < len t.kids; ka++)
				if(t.kids[ka].kind != Css->Kws)
					nk++;
			if(nk != len t.kids) {
				t = ref *t;
				kids := array[nk] of ref Css->Tok;
				nk = 0;
				for(ka = 0; ka < len t.kids; ka++)
					if(t.kids[ka].kind != Css->Kws)
						kids[nk++] = t.kids[ka];
				t.kids = kids;
			}
			case t.s {
			"attr" =>
				if(len t.kids > 0 && t.kids[0].kind == Css->Kident) {
					an := t.kids[0].s;
					if(!b.d.xml)
						an = lower(an);	# HTML attributes match regardless of case; XML's exactly
					s += b.d.attr(n, an);
				}
			"counter" or "counters" =>
				if(len t.kids > 0 && t.kids[0].kind == Css->Kident) {
					sty := "decimal";
					sep := "";
					for(k := 1; k < len t.kids; k++)
						if(t.kids[k].kind == Css->Kident)
							sty = lower(t.kids[k].s);
						else if(t.kids[k].kind == Css->Kstring)
							sep = t.kids[k].s;
					ordered(b.d);
					if(t.s == "counter")
						s += counterrep(sty, counter(b, t.kids[0].s));
					else
						s += counters(b, t.kids[0].s, sep, sty);
				}
			}
		Css->Kident =>
			# quotes: the pair for the nesting depth, the last pair
			# beyond them (CSS 2.2 §12.3.2); none shows nothing
			q := st.quotes;
			if(q == nil)
				q = defaultquotes;
			case lower(t.s) {
			"open-quote" or "close-quote" or "no-open-quote" or "no-close-quote" =>
				ordered(b.d);
			}
			case lower(t.s) {
			"open-quote" =>
				s += quotemark(q, b.qdepth, 0);
				b.qdepth++;
			"close-quote" =>
				# one with no open quote before it shows nothing, as
				# browsers have it (content-056)
				if(b.qdepth > 0) {
					b.qdepth--;
					s += quotemark(q, b.qdepth, 1);
				}
			"no-open-quote" =>
				b.qdepth++;
			"no-close-quote" =>
				if(b.qdepth > 0)
					b.qdepth--;
			}
		}
	}
	return s;
}

defaultquotes := array[] of {"“", "”", "‘", "’"};

quotemark(q: array of string, depth, close: int): string
{
	n := len q / 2;
	if(n == 0)
		return "";
	if(depth >= n)
		depth = n - 1;
	return q[2*depth + close];
}

counter(b: ref B, nm: string): int
{
	for(l := b.counters; l != nil; l = tl l)
		if((hd l).name == nm)
			return (hd l).val;
	return 0;
}

# counters(): every counter of the name in scope, outermost first.
counters(b: ref B, nm, sep, sty: string): string
{
	s := "";
	for(l := b.counters; l != nil; l = tl l)
		if((hd l).name == nm) {
			if(s != nil)
				s = sep + s;
			s = counterrep(sty, (hd l).val) + s;
		}
	return s;
}

marker(b: ref B, n: int, st: ref St, pseudo: int): ref Box
{
	v := counter(b, "list-item");
	m := newbox(Kmarker, 1, n, st);
	ms := b.c.marker[n];
	if(pseudo)
		ms = st.pmarker;	# ::before::marker: its own, not the element's ::marker (nested-marker, nested-marker-styling)
	if(ms != nil && ms.content != nil)
		m.text = content(b, n, ms);
	else {
		case st.liststyle {
		"disc" or "circle" or "square" or "none" or "disclosure-open" or "disclosure-closed" =>
			;
		* =>
			ordered(b.d);	# its number shows
		}
		m.text = markertext(st.liststyle, v);
		# list-style-image, once loaded, is the marker in place of
		# its text, whatever list-style-type (CSS Lists 3 §3.1)
		# One with no natural size (a gradient, an SVG with no width
		# and height) is a square half the font's ascent (Blink's
		# LayoutListMarkerImage::DefaultSize; list-style-image-gradients)
		dsz := int (face(st).ascent / 2.0);
		if((u := listurl(st)) != nil && (img := urlimage(u, st)) != nil) {
			m.img = img;
			m.iw = dp(img.r.dx());
			m.ih = dp(img.r.dy());
			for(sl := bgsvgs; sl != nil; sl = tl sl)
				if((hd sl).t0 == u) {
					(sw, sh, nil, nil, nil) := svgintrinsic((hd sl).t1);
					if(sw < 0 && sh < 0)
						(m.iw, m.ih) = (dsz, dsz);
					break;
				}
			m.text = "";
		} else if(st.listimage != nil && st.listimage.kind == Css->Kfunction && st.listimage.s != "url" && dsz > 0 && display != nil) {
			gi := display.newimage(Rect((0, 0), (dsz, dsz)), Draw->RGBA32, 0, Draw->Transparent);
			if(gi != nil) {
				paintgradient(gi, m, gi.r, ref Style->Bg(st.listimage, 0, 0, Style->Len(Style->Lpx, 0.0, 0.0, nil), Style->Len(Style->Lpx, 0.0, 0.0, nil), Style->Len(Style->Lauto, 0.0, 0.0, nil), Style->Len(Style->Lauto, 0.0, 0.0, nil), Style->BOXborder, Style->BOXborder, 0, 0));
				m.img = gi;
				(m.iw, m.ih) = (dsz, dsz);
				m.text = "";
			}
		}
	}
	if(ms != nil)
		m.st = ms;
	return m;
}

# a marker of a symbol (disc, circle, square, a disclosure triangle):
# its text the style's, not ::marker content or a string
symbolmarker(b: ref Box): int
{
	case b.st.liststyle {
	"disc" or "circle" or "square" or "disclosure-open" or "disclosure-closed" =>
		return b.text == markertext(b.st.liststyle, 0);
	}
	return 0;
}

# A marker's text: the counter's representation and the style's suffix.
markertext(ls: string, v: int): string
{
	if(len ls > 0 && ls[0] == '"')
		return ls[1:];
	case ls {
	"none" =>
		return "";
	"disc" or "circle" or "square" or "disclosure-closed" or "disclosure-open" =>
		return counterrep(ls, v) + " ";
	}
	return counterrep(ls, v) + ". ";
}

# A counter value in a counter style, without the suffix.
counterrep(ls: string, v: int): string
{
	case ls {
	"none" =>
		return "";
	"disc" =>
		return "•";
	"circle" =>
		return "◦";
	"square" =>
		return "▪";
	"disclosure-closed" =>
		return "▸";
	"disclosure-open" =>
		return "▾";
	"decimal-leading-zero" =>
		if(v < 10 && v >= 0)
			return "0" + string v;
		if(v > -10 && v < 0)
			return "-0" + string -v;
		return string v;
	"lower-alpha" or "lower-latin" =>
		return alpha(v, 'a');
	"upper-alpha" or "upper-latin" =>
		return alpha(v, 'A');
	"lower-roman" =>
		return lower(roman(v));
	"upper-roman" =>
		return roman(v);
	"lower-greek" =>
		return alpha(v, 16r3b1);
	"armenian" or "upper-armenian" =>
		return armenian(v, 16r531);
	"lower-armenian" =>
		return armenian(v, 16r561);
	"georgian" =>
		return georgian(v);
	}
	return string v;
}

# Armenian numerals (Counter Styles 3 §6.2): additive, a letter for
# each digit of each power of ten up to 9999, in alphabet order
armenian(v, base: int): string
{
	if(v <= 0 || v >= 10000)
		return string v;
	s := "";
	for(k := 0; v > 0; k++) {
		d := v % 10;
		v /= 10;
		if(d > 0) {
			c := "";
			c[0] = base + 9*k + d - 1;
			s = c + s;
		}
	}
	return s;
}

georgianvals := array[] of {10000, 9000, 8000, 7000, 6000, 5000, 4000, 3000, 2000, 1000,
	900, 800, 700, 600, 500, 400, 300, 200, 100, 90, 80, 70, 60, 50, 40, 30, 20, 10,
	9, 8, 7, 6, 5, 4, 3, 2, 1};
georgiansyms := array[] of {16r10F5, 16r10F0, 16r10EF, 16r10F4, 16r10EE, 16r10ED, 16r10EC, 16r10EB, 16r10EA, 16r10E9,
	16r10E8, 16r10E7, 16r10E6, 16r10E5, 16r10E4, 16r10F3, 16r10E2, 16r10E1, 16r10E0, 16r10DF, 16r10DE, 16r10DD, 16r10F2, 16r10DC, 16r10DB, 16r10DA, 16r10D9, 16r10D8,
	16r10D7, 16r10F1, 16r10D6, 16r10D5, 16r10D4, 16r10D3, 16r10D2, 16r10D1, 16r10D0};

# Georgian numerals: additive, up to 19999
georgian(v: int): string
{
	if(v <= 0 || v >= 20000)
		return string v;
	s := "";
	for(i := 0; i < len georgianvals; i++)
		while(v >= georgianvals[i]) {
			c := "";
			c[0] = georgiansyms[i];
			s += c;
			v -= georgianvals[i];
		}
	return s;
}

alpha(v, base: int): string
{
	if(v <= 0)
		return string v;
	s := "";
	while(v > 0) {
		v--;
		c := "";
		c[0] = base + v % 26;
		s = c + s;
		v /= 26;
	}
	return s;
}

roman(v: int): string
{
	if(v <= 0 || v >= 4000)
		return string v;
	vals := array[] of {1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1};
	syms := array[] of {"M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I"};
	s := "";
	for(i := 0; i < len vals; i++)
		while(v >= vals[i]) {
			s += syms[i];
			v -= vals[i];
		}
	return s;
}

# Replaced and form-control elements.
replaced(b: ref B, n: int, st: ref St): ref Box
{
	nd := b.d.nodes[n];
	inl := 1;
	case st.display {
	Style->Dblock or Style->Dlistitem or Style->Dflowroot or Style->Dflex or Style->Dgrid or Style->Dgridlanes or Style->Dtable =>
		inl = 0;
	}
	if(nd.ns == Dom->SVG && nd.name == "svg") {
		# an SVG root's intrinsic size (SVG 2 §8.6), as an <img> of one
		# has it (svgdims): the width and height it gives, a percentage
		# of the containing block, the viewBox's ratio; with a ratio
		# alone it fills the containing block's width (CSS 2.2 §10.3.2),
		# with nothing 300 by 150.  Google's icons, viewBox only, were
		# 300 square in a 24px button.
		r := newbox(Kreplaced, inl, n, st);
		r.svg = 1;
		wa := b.d.attr(n, "width");
		ha := b.d.attr(n, "height");
		r.iw = dp(dimattr(wa, 0));
		r.ih = dp(dimattr(ha, 0));
		r.ipw = pctattr(wa);
		r.iph = pctattr(ha);
		if((vb := viewbox(b.d.attr(n, "viewBox"))) != nil && vb[2] > 0.0 && vb[3] > 0.0)
			r.iratio = vb[2] / vb[3];
		else if(r.iw > 0 && r.ih > 0)
			r.iratio = real r.iw / real r.ih;
		return r;
	}
	if(nd.ns != Dom->HTML)
		return nil;
	case nd.tag {
	Dom->Timg =>
		r := newbox(Kreplaced, inl, n, st);
		src := imgsrc(b.d, n);
		if(src != nil)
			r.url = style->resolveurl(b.d.url, src);
		r.text = b.d.attr(n, "alt");
		return r;
	Dom->Tobject or Dom->Tembed =>
		for(ol := objects; ol != nil; ol = tl ol) {
			(on, kind, url) := hd ol;
			if(on != n)
				continue;
			r := newbox(Kreplaced, inl, n, st);
			if(kind == Oimage)
				r.url = url;
			else {
				r.iw = dp(300);
				r.ih = dp(150);
			}
			return r;
		}
		# not renderable: its contents, as an ordinary element (an
		# embed shows nothing then but its box)
		if(nd.tag == Dom->Tembed) {
			r := newbox(Kreplaced, inl, n, st);
			r.iw = dp(300);
			r.ih = dp(150);
			return r;
		}
	Dom->Tvideo or Dom->Tcanvas or Dom->Tiframe =>
		r := newbox(Kreplaced, inl, n, st);
		r.iw = dp(300);
		r.ih = dp(150);
		if(nd.tag == Dom->Tcanvas) {
			# its bitmap's size (HTML §4.12.5: 300 by 150 by default)
			r.iw = dp(dimattr(b.d.attr(n, "width"), 300));
			r.ih = dp(dimattr(b.d.attr(n, "height"), 150));
			# what its 2D context has drawn, as an image (dom.js)
			if((bm := b.d.attr(n, "\u0000bitmap")) != nil)
				r.url = bm;
		}
		if(nd.tag == Dom->Tvideo && (p := b.d.attr(n, "poster")) != nil)
			r.url = style->resolveurl(b.d.url, p);
		if(nd.tag == Dom->Tiframe) {
			# the document shown, fetched and rendered by page
			if((src := b.d.attr(n, "src")) != nil)
				r.url = style->resolveurl(b.d.url, src);
			else if(b.d.hasattr(n, "srcdoc"))
				r.url = "about:srcdoc";
			# frame-sizing: content-height, and its document agreed:
			# the document's height is the frame's natural height
			if(st.framesizing == 2)
				for(ol := objects; ol != nil; ol = tl ol) {
					(on, kind, h) := hd ol;
					if(on == n && kind == Osized)
						r.ih = int h;
				}
		}
		return r;
	Dom->Tinput =>
		t := lower(b.d.attr(n, "type"));
		r := newbox(Kreplaced, inl, n, st);
		case t {
		"checkbox" or "radio" =>
			r.iw = r.ih = dp(13);
		"submit" or "reset" or "button" =>
			r.text = b.d.attr(n, "value");
			if(r.text == nil)
				case t {
				"submit" => r.text = "Submit";
				"reset" => r.text = "Reset";
				}
		"image" =>
			if((src := b.d.attr(n, "src")) != nil)
				r.url = style->resolveurl(b.d.url, src);
		"range" =>
			r.iw = dp(129);
			r.ih = dp(16);
		"color" =>
			r.iw = dp(50);
			r.ih = dp(27);
		* =>
			r.text = b.d.attr(n, "value");
			if(t == "password" && r.text != "") {
				# drawn masked: a page painted (Xenith, a
				# screenshot) never shows what was typed
				m := "";
				for(i := 0; i < len r.text; i++)
					m[i] = '•';
				r.text = m;
			}
			if(r.text == "") {
				r.text = b.d.attr(n, "placeholder");
				r.hint = placeholder(b, n);
				if(r.hint == 0)
					r.text = nil;	# ::placeholder makes it invisible (opacity: 0 until focused)
			}
			if(!textfield(b.d, n)) {
				r.iw = int (st.fontsize * 10.0);	# about 20 characters
				r.ih = ir(lineheight(st, face(st)));	# a line
			}	# (a text field is sized by replacedsize, by its size attribute)
		}
		return r;
	Dom->Ttextarea =>
		return nil;	# a block of its text, laid out as pre-wrap (the UA sheet); sized by cols and rows
	Dom->Tselect =>
		r := newbox(Kreplaced, inl, n, st);
		# the first selected option, else the first
		sel := "";
		for(o := nd.first; o != 0; o = next(b.d, o, n))
			if(b.d.nodes[o].tag == Dom->Toption && !undisplayed(b, o, n)) {
				if(sel == "" || b.d.hasattr(o, "selected"))
					sel = b.d.textof(o);
				if(b.d.hasattr(o, "selected"))
					break;
			}
		# the arrow is the control's own: with appearance: none the
		# page draws its (DuckDuckGo's chevron, an ::after), and there
		# were two
		r.text = squash(sel);
		if(st.appearance)
			r.text += " ▾";
		return r;
	}
	return nil;
}

# is node o, or one of its ancestors below top, display: none?  (an
# option so is not shown: select-4-option-optgroup-display-none)
undisplayed(b: ref B, o, top: int): int
{
	for(; o != 0 && o != top; o = b.d.nodes[o].parent)
		if(o < len b.c.st && (st := b.c.st[o]) != nil && st.display == Style->Dnone)
			return 1;
	return 0;
}

next(d: ref Doc, n, top: int): int
{
	if(d.nodes[n].first != 0)
		return d.nodes[n].first;
	while(n != top && n != 0) {
		if(d.nodes[n].next != 0)
			return d.nodes[n].next;
		n = d.nodes[n].parent;
	}
	return 0;
}

dimattr(s: string, dflt: int): int
{
	if(s == nil)
		return dflt;
	v := 0;
	for(i := 0; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
		v = v*10 + s[i] - '0';
	if(i == 0 || i < len s && s[i] == '%')
		return dflt;
	return v;
}

# a dimension attribute's percentage, or 0
pctattr(s: string): real
{
	s = trimsp(s);
	if(len s < 2 || s[len s - 1] != '%')
		return 0.0;
	return real s[0:len s - 1];
}


squash(s: string): string
{
	r := "";
	sp := 1;
	for(i := 0; i < len s; i++)
		if(iswhite(s[i])) {
			if(!sp)
				r[len r] = ' ';
			sp = 1;
		} else {
			r[len r] = s[i];
			sp = 0;
		}
	if(len r > 0 && r[len r - 1] == ' ')
		r = r[0:len r - 1];
	return r;
}

rev(l: list of ref Box): list of ref Box
{
	r: list of ref Box;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

toarray(l: list of ref Box): array of ref Box
{
	a := array[len l] of ref Box;
	for(i := 0; l != nil; l = tl l)
		a[i++] = hd l;
	return a;
}

lower(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			break;
	if(i == len s)
		return s;
	r := s;
	for(; i < len r; i++)
		if(r[i] >= 'A' && r[i] <= 'Z')
			r[i] += 'a' - 'A';
	return r;
}

# ---- geometry ----

L: adt {
	vw, vh:	int;		# viewport: the initial containing block
	root:	ref Box;
	pending:	list of ref Abs;	# absolutely positioned boxes awaiting their containing block
};

# an absolutely positioned box, its containing block (nil: the initial
# one) and its static position, relative to the border box of sparent
Abs: adt {
	box:	ref Box;
	cb:	ref Box;
	sparent:	ref Box;
	sx, sy:	int;
	frag:	ref Frag;	# an inline-level box's place on its line, once the line is aligned (else nil)
	rightedge:	int;	# sx is the hypothetical box's right edge: its static parent is right-to-left (§10.3.7)
	area:	ref Rect;	# a grid area that is its containing block instead, in cb's coordinates (Grid 2 §9)
	icb:	ref Box;	# a positioned inline box whose padding box is the containing block (§10.1): cb is its block container, and area is set from its fragments once laid out
	flexsp:	int;		# how area serves: 1, 2 a flex container's child, its static position as the sole item of a row or column container (Flexbox §4.1), area being the content box once laid out; 3 a grid's child likewise, in its content box (Grid 2 §9.2); 4 a grid's descendant, whose area is the containing block only, the static position its own
	seq:	int;		# made abseq'th (Memo)
	garea:	ref Rect;	# flexsp 3: the grid area its lines name, in the grid's coordinates, edges with no line the content box's (grid-abspos-staticpos-align-self-safe-outer-cb-001)
};

# k's absolutely positioned box awaits its containing block: a box laid
# out again (each pass of a flex container over its items, each
# intrinsic measure) registers its descendants again, and only the
# newest, from the last pass, is to be laid out, once
pend(l: ref L, a: ref Abs)
{
	a.seq = ++abseq;
	pre: list of ref Abs;
	for(p := l.pending; p != nil; p = tl p) {
		if((hd p).box == a.box) {
			p = tl p;
			for(; pre != nil; pre = tl pre)
				p = hd pre :: p;
			l.pending = a :: p;
			return;
		}
		pre = hd p :: pre;
	}
	l.pending = a :: l.pending;
}

# the static position's x: the content box's start edge, which is the
# right one in a right-to-left block
staticx(b: ref Box): int
{
	if(b.st.dirrtl)
		return b.w - b.br - b.pr;
	return b.bl + b.pl;
}

# Floats placed in a block formatting context, as margin-box rectangles
# in the coordinates of the context's root border box.
Fctx: adt {
	left, right:	list of Rect;
	fr:	list of (Rect, real);	# a float's inner edge (a left one's right, a right one's left) less where it is, to the fraction (boxfrac)
	vf:	list of (Rect, real, real);	# a float's true top and bottom less its rectangle's, to the fraction
};

Margin: adt {
	pos, neg:	int;	# largest positive, most negative
	fpos, fneg:	real;	# the fractions they were rounded by (true = pos + fpos)
};

collapse(a, b: Margin): Margin
{
	if(b.pos > a.pos || b.pos == a.pos && b.fpos > a.fpos) {
		a.pos = b.pos;
		a.fpos = b.fpos;
	}
	if(b.neg < a.neg || b.neg == a.neg && b.fneg < a.fneg) {
		a.neg = b.neg;
		a.fneg = b.fneg;
	}
	return a;
}

mval(m: int): Margin
{
	return mvalf(m, 0.0);
}

# a margin of m px rounded from m+f
mvalf(m: int, f: real): Margin
{
	if(m < 0 || m == 0 && f < 0.0)
		return Margin(0, m, 0.0, f);
	return Margin(m, 0, f, 0.0);
}

msum(m: Margin): int
{
	return m.pos + m.neg;
}

# the fraction a collapsed set of margins was rounded by
msumf(m: Margin): real
{
	return m.fpos + m.fneg;
}

# b's top and bottom margins, with their fractions
mtop(b: ref Box, cbw: int): Margin
{
	return mvalf(b.mt, mfrac(b.st.mt, b.mt, cbw));
}

mbot(b: ref Box, cbw: int): Margin
{
	return mvalf(b.mb, mfrac(b.st.mb, b.mb, cbw));
}

laygen := 0;	# which lay() this is: stamps the intrinsic-width cache

# A flex or grid container, or a table, gives an item a height of its
# own choosing (a stretched item's cross size, a column item's main
# size, a cell's row height).  That height is definite for the item's
# content (Flexbox §9.8): percentages inside resolve against it, and
# boxes positioned against it find it.  The container lays the item
# out with its height imposed; specheight hands it over.
imposed: ref Box;
# visibility: collapse: the struts of collapsed flex items, from the
# first layout of their container (Flexbox §4.4, §9.4 step 15)
fstrut: list of (ref Box, int);
imposedh: int;

specheight(b: ref Box, cbh: int): int
{
	if(b == imposed)
		return imposedh;
	if(b == asauto)
		return -1;
	if(cbh < 0 && b.st.height.pct != 0.0 && b.st.minheight.kind != Style->Lauto && b.parent != nil && b.parent.kind == Kcell && isscroller(b))
		return 0;	# a cell's scroller of a percentage height and a min-height gives the cell that alone (percentage-sizing-of-table-cell-007; with none, its content: -children-005)
	return spech(b, b.st.height, cbh);
}

asauto: ref Box;	# being measured for its content height: its height property is ignored

# k's content height: its height as if auto (the max-content block
# size, CSS Sizing 3 §5.2), laid out at its width k.w
contentheightof(l: ref L, k: ref Box, cw: int): int
{
	outer := asauto;
	asauto = k;
	measuring++;
	layblock(l, k, cw, -1, nil, 0, 0);
	measuring--;
	asauto = outer;
	if(k.st.aspect > 0.0 && k.kind != Kreplaced) {
		# an aspect ratio gives an auto height from the width
		ah := ir(real (k.w - hextra(k)) / k.st.aspect) + vextra(k);
		if(ah > k.h)
			k.h = ah;
	}
	return k.h;
}

# lay k out again with the height h (its border box) imposed, if its
# content would come out differently for knowing it
imposeh(l: ref L, k: ref Box, h, cbw, cbh: int)
{
	if(!measuring && heightmatters(k)) {	# even when h is what it had: it is definite now
		outer := imposed;
		outerh := imposedh;
		imposed = k;
		imposedh = h;
		layblock(l, k, cbw, cbh, nil, 0, 0);
		imposed = outer;
		imposedh = outerh;
	}
	k.h = h;
}

seethrough(o: int): int
{
	return o == Style->Ovisible || o == Style->Oclip;
}

# whether a row flex container's item k is stretched to its line's cross size
flexstretched(k: ref Box, st: ref Style->St): int
{
	ks := k.st;
	al := ks.alignself;
	if(al == Style->ALauto)
		al = st.alignitems;
	if(al == Style->ALnormal)
		al = Style->ALstretch;
	return al == Style->ALstretch && ks.height.kind == Style->Lauto &&
		ks.mt.kind != Style->Lauto && ks.mb.kind != Style->Lauto;
}

# A column item stretched across the line: its width is the line's.
flexstretchedw(k: ref Box, st: ref Style->St): int
{
	ks := k.st;
	al := ks.alignself;
	if(al == Style->ALauto)
		al = st.alignitems;
	return (al == Style->ALnormal || al == Style->ALstretch) &&
		ks.ml.kind != Style->Lauto && ks.mr.kind != Style->Lauto;
}

# Would b's content come out differently if its height were known?
# Percentage heights, and boxes positioned against it.
heightmatters(b: ref Box): int
{
	# its content aligned in it: a button's centred, align-content
	# (position-absolute-semi-replaced-stretch-button)
	if(b.kind == Kblock && b.orth == nil && (contentaligned(b.st.aligncontent) || b.st.aligncontent == Style->ALnormal && istag(b, Dom->Tbutton)))
		return 1;
	return heightmatters1(b);
}

contentaligned(ac: int): int
{
	return ac != Style->ALnormal && ac != Style->ALstart && ac != Style->ALstretch;
}

heightmatters1(b: ref Box): int
{
	if(b.kind == Kflex || b.kind == Kgrid || b.kind == Ktable)
		return 1;	# its items stretch or grow into it, or its rows are sized by it
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.kind == Ktext || k.kind == Kmarker)
			continue;
		st := k.st;
		if(st.height.pct != 0.0 || st.minheight.pct != 0.0 || st.maxheight.pct != 0.0 || isabs(k) ||
		   st.height.kind == Style->Lstretch || st.minheight.kind == Style->Lstretch ||	# stretched to it (stretch/cache-miss-002)
		   st.maxheight.kind == Style->Lstretch ||
		   st.basis.pct != 0.0 && b.kind == Kflex && b.st.flexdir >= 2 ||	# a column item's percentage basis
		   st.position == Style->Prelative && (st.top.pct != 0.0 || st.bottom.pct != 0.0))	# offset by a percentage of it (position-relative-percentage-top-002)
			return 1;
		if(heightmatters1(k))
			return 1;
	}
	return 0;
}

lay(root: ref Box, width, height: int)
{
	if(root.doc != nil)
		curdoc = root.doc;	# a frame's document may have been built since
	if(curdoc != facedoc) {
		faces = array[Nfacecache] of list of (ref St, ref Typeface);	# another page's styles, kept alive by nothing else
		facedoc = curdoc;
	}
	if(curdoc != tsegdoc) {
		# another page's words: their items hold its boxes, and so the
		# page (left for about:blank, all 190 MB of a long page stayed)
		tsegs = nil;
		tsegdoc = curdoc;
	}
	if(lastroot != nil && lastroot.doc == curdoc)
		inflow();	# (kept boxes back in the flow; another document's left as they are)
	unscroll(curdoc);
	gridrecs = nil;
	laygen++;
	mcs = nil;
	absicbs = nil;
	fslegs = nil;
	memos = nil;
	nmemo = 0;
	(layvw, layvh) = (width, height);
	orthc = nil;
	l := ref L(width, height, root, nil);
	# a vertical root fills the viewport's height, its inline size
	rootshell = root;
	edges(root, width);
	(osb0, osh0) := (stretchbox, stretchbh);
	if(root.orth != nil && root.st.height.kind == Style->Lauto)
		(stretchbox, stretchbh) = (root, height - root.mt - root.mb);
	sizew(root, width, height);
	rfloat := root.st.float != Style->Fnone && root.st.width.kind == Style->Lauto && root.kind != Ktable && !isabs(root);
	if(rfloat) {
		# a floating root is as wide as its content, within the
		# viewport (floats/float-root)
		(mn, mx) := intrinsic(root);
		root.w = clampw(root, fit(mn, mx, width) - mgs(root), width);
	}
	layblock(l, root, width, height, ref Fctx(nil, nil, nil, nil), root.ml, root.mt);
	(stretchbox, stretchbh) = (osb0, osh0);
	root.x = root.ml;
	root.y = root.mt;
	if(rfloat && root.st.float == Style->Fright)
		root.x = width - root.mr - root.w;
	else if(root.orth != nil && (root.orth.st.wmode == Style->WMvrl || root.orth.st.wmode == Style->WMsrl))
		root.x = width - root.mr - root.w;	# the initial containing block's block start is the root's: its right (top-layer-box-uses-icb-vrl-ltr)
	rootinsets(root, width, height);
	# boxes whose containing block is the viewport, in document order
	# (pending is newest first; pos lists are kept newest first too),
	# and then those that laying them out found: a fixed box inside a
	# fixed box (github.com's header, in its fixed wrapper) was left
	# unlaid, at 0,0 and no size
	for(;;) {
		vp, rest: list of ref Abs;
		for(p := l.pending; p != nil; p = tl p)
			if((hd p).cb == nil)
				vp = hd p :: vp;
			else
				rest = hd p :: rest;
		if(vp == nil)
			break;
		for(l.pending = nil; rest != nil; rest = tl rest)
			l.pending = hd rest :: l.pending;
		for(; vp != nil; vp = tl vp) {
			a := hd vp;
			if(a.icb != nil && a.area == nil)
				a.area = inlinearea(root, a.icb);
			if(a.icb != nil && a.area == nil && !underclamp(a.icb))
				a.area = emptyicb(a, root);
			if(a.flexsp >= 1 && a.flexsp <= 3 && a.area == nil) {
				a.area = flexarea(root, a.sparent);
				if(a.flexsp == 3 && a.garea != nil)
					a.area = ref (*a.garea).addpt(a.area.min.sub((a.sparent.bl + a.sparent.pl, a.sparent.bt + a.sparent.pt)));
			}
			layabs(l, a, root, Rect((-root.x, -root.y), (width - root.x, height - root.y)));
			if(a.icb != nil && a.area == nil && underclamp(a.icb))
				clamphide(a.box);	# (as positioned())
		}
	}
	l.pending = nil;
	orthfinal(root);
	shiftmarkers(root);
	stuck = nil;
	stuckf = nil;
	stucka = nil;
	applyscrolls(root);
	(lastroot, lastvw, lastvh) = (root, width, height);
	stickies(root, 0, 0, nil, width, height);
	number(root, 1);
	if(colgs != nil && !colrelay && colmarkers()) {
		# the groups have their columns' markers now: lay out again
		# with them (column-scroll-marker-001)
		colrelay = 1;
		ss: list of (int, int, int);	# (where it is scrolled, as setscrolls has them)
		for(sl := scrolledl; sl != nil; sl = tl sl)
			if((hd sl).doc == curdoc)
				ss = ((hd sl).box.node, (hd sl).x, (hd sl).y) :: ss;
		scrollset = ss;
		lay(root, width, height);
		colrelay = 0;
	}
}

# A multicol scroll container's ::column::scroll-marker (Multicol 2 §5):
# one in its ::scroll-marker-group for each column the layout made, the
# first the current one, after the markers of its elements
Colg: adt {
	g, box:	ref Box;	# the group, the container
	b:	ref B;
	n:	int;		# the container's node
	kids:	array of ref Box;	# the group's own
	ncol:	int;		# the markers it has, or -1
	cur:	int;		# the current one's column
	ctrs:	list of ref Ctr;	# the counters as they were at the group
};

ctrcopy(l: list of ref Ctr): list of ref Ctr
{
	r: list of ref Ctr;
	for(; l != nil; l = tl l)
		r = ref *hd l :: r;
	o: list of ref Ctr;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}
colgs: list of ref Colg;
colrelay := 0;

# the current column of a multicol scroller's nc: chosen as a scroll
# marker's target is, each column a target
colcur(box: ref Box, mc: ref Mc, nc: int): int
{
	if(mc == nil || nc <= 1)
		return 0;
	(sx, nil, cw, ch, sw, nil) := scrollof(box);
	a := array[nc] of ref Sttarget;
	pos := array[nc] of int;
	for(i := 0; i < nc; i++) {
		a[i] = ref Sttarget(i, i * (mc.w + mc.g), 0, mc.w, ch, box);
		t := a[i];
		p := sx;
		if(t.x < sx || t.w > cw)
			p = t.x;
		else if(t.x + t.w > sx + cw)
			p = t.x + t.w - cw;
		pos[i] = p;
	}
	if(len (a = stpick(a, pos, sx, cw, sw - cw)) == 0)
		return 0;
	if(sx > 0 && sx >= sw - cw)
		return a[len a - 1].node;	# scrolled to its end: the last of those there
	return a[0].node;
}

colmarkers(): int
{
	changed := 0;
	for(l := colgs; l != nil; l = tl l) {
		cg := hd l;
		nc := 0;
		if((mc := mcof(cg.box)) != nil)
			nc = mc.n;
		else if(ismc0(cg.box))
			nc = 1;
		cur := colcur(cg.box, mc, nc);
		if(nc == cg.ncol && cur == cg.cur)
			continue;
		(cg.ncol, cg.cur) = (nc, cur);
		changed = 1;
		cm := cg.b.c.colmarker[cg.n];	# (blockified, if the group is a flex or grid container)
		b := ref *cg.b;
		b.counters = ctrcopy(cg.ctrs);	# (made again as often as the columns change: counted from the group each time)
		mk: list of ref Box;
		for(i := 0; i < nc; i++) {
			ms := cm[0];
			if(i == cur && cm[1] != nil)
				ms = cm[1];
			if((k := generated(b, cg.n, ms)) != nil)
				mk = k :: mk;	# (generated in order: counters count up, column-scroll-marker-counters)
		}
		r: list of ref Box;
		for(; mk != nil; mk = tl mk)
			r = hd mk :: r;
		for(i = len cg.kids - 1; i >= 0; i--)
			r = cg.kids[i] :: r;
		cg.g.kids = fixkids(cg.g, r);
		setparents(cg.g, 0);	# (the group holds fixed boxes: layout containment)
	}
	return changed;
}

layvw, layvh: int;	# the viewport of the layout under way

# ---- a fieldset's rendered legend (HTML §15.3.13) ----
# Its first legend child that is not floated or absolutely positioned:
# out of the fieldset's flow, as wide as its content (a float's width),
# at the inline start of the fieldset's content box (auto margins move
# it), its margin box in the block-start border, which is as thick as
# the legend is tall; the border is drawn at the legend's middle with a
# gap where the legend is (fieldset-painting-order, legend-tall)
Fsleg: adt {
	fs, leg:	ref Box;
	bt:	int;	# the border's own width
	off:	int;	# where it is drawn
};
fslegs: list of ref Fsleg;
fsbusy: ref Box;

legendof(b: ref Box): int
{
	if(b.orth != nil || vert(b.st.wmode))
		return -1;
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(istag(k, Dom->Tlegend))
			if(!isfloat(k) && !isabs(k) && k.kind != Kinline && k.kind != Ktext)
				return i;
	}
	return -1;
}

layfieldset(l: ref L, b: ref Box, li, cbw, cbh: int, fc: ref Fctx, ox, oy: int): (Margin, Margin, int)
{
	k := b.kids[li];
	bt0 := b.st.bt;
	cw := b.w - hextra(b);
	if(cw < 0)
		cw = 0;
	floatwidth(k, cw, -1);
	layblock(l, k, cw, -1, nil, 0, 0);
	# the border centred on the legend's border box, never above the
	# fieldset's top, or the legend in the border when that is thicker
	# than its margin box (legend-block-margins, -2)
	(y, off) := (k.mt, 0);
	if(k.mt + k.h + k.mb > bt0)
		off = max(0, k.mt + (k.h - bt0) / 2);
	else
		y += max(0, (bt0 - k.h) / 2);
	# when above the fieldset, its border box ends no higher than the
	# border does
	y = max(y, min(0, bt0 - k.h));
	nbt := max(off + bt0, y + k.h + k.mb);
	# laid out with the legend's part beyond the border as the first
	# thing in its content, which a height, a maximum, an aspect ratio
	# or a contained size it is given includes (scroll-marker-group-011,
	# fieldset-element-002, contain-intrinsic-size-014)
	sp := newbox(Kblock, 0, 0, style->anon(nil, Style->Dblock));
	sp.st.height = Style->Len(Style->Lpx, real (nbt - bt0), 0.0, nil);
	sp.parent = b;
	kids := b.kids;
	nk := array[len kids] of ref Box;
	nk[0] = sp;
	nk[1:] = kids[0:li];
	nk[li+1:] = kids[li+1:];
	b.kids = nk;
	b.bt = bt0;
	ob := fsbusy;
	fsbusy = b;
	(r1, r2, r3) := layblock(l, b, cbw, cbh, fc, ox, oy);
	fsbusy = ob;
	b.bt = nbt;
	# its border box at least its borders and padding below where the
	# border is drawn, a height too small for the legend's part
	# beyond the border notwithstanding (legend-tall)
	b.h = max(b.h, off + bt0 + b.pt + b.pb + b.bb);
	# the legend back where it was among the boxes
	b.kids = kids;
	x := b.bl + b.pl + k.ml;
	room := cw - (k.ml + k.w + k.mr);
	if(room > 0) {
		if(k.st.ml.kind == Style->Lauto && k.st.mr.kind == Style->Lauto)
			x += room / 2;
		else if(k.st.ml.kind == Style->Lauto)
			x += room;
	}
	if(b.st.dirrtl && k.st.ml.kind != Style->Lauto && k.st.mr.kind != Style->Lauto)
		x = b.w - b.br - b.pr - k.mr - k.w;
	(k.x, k.y) = (x, y);
	fslegs = ref Fsleg(b, k, bt0, off) :: fslegs;
	return (r1, r2, r3);
}

fslegof(b: ref Box): ref Fsleg
{
	for(l := fslegs; l != nil; l = tl l)
		if((hd l).fs == b)
			return hd l;
	return nil;
}

# its background from the border's top, which is the legend's middle,
# and its border with a gap for the legend
paintfieldset(dst: ref Image, b: ref Box, r: Rect, f: ref Fsleg)
{
	obt := b.bt;
	rr := r;
	rr.min.y += f.off;
	b.bt = f.bt;
	{
		paintbackground(dst, b, rr);
		k := f.leg;
		(gx0, gx1) := (r.min.x + k.x, r.min.x + k.x + k.w);
		oc := dst.clipr;
		clips := array[] of {
			Rect((rr.min.x, rr.min.y), (gx0, rr.max.y)),
			Rect((gx1, rr.min.y), (rr.max.x, rr.max.y)),
			# the cut-out is the legend's width from the border box's
			# top down to the legend's bottom or the border's,
			# whichever border it falls on, as Blink's
			# (fieldset-border-gap-negative-margin)
			Rect((gx0, r.min.y + max(k.y + k.h, f.off + f.bt)), (gx1, rr.max.y)),
		};
		for(i := 0; i < len clips; i++) {
			c := intersect(oc, clips[i]);
			if(!rectok(c))
				continue;
			dst.clipr = c;
			paintborders(dst, b, rr);
		}
		dst.clipr = oc;
	} exception e {
	"*" =>
		b.bt = obt;
		raise e;
	}
	b.bt = obt;
}

# the root element's own insets: positioned absolutely or fixed, it is
# placed in the initial containing block; relatively, moved by them
# (abspos-containing-block-initial-004a..d)
# an auto-width box beside floats: its margins as they count there, a
# positive one only where it reaches past the float on its side (Blink
# lays its margin over the float: floats-wrap-bfc-with-margin-001)
sidem(k: ref Box, autow, lx, rx, cx, cw, rtl: int): (int, int)
{
	(ml, mr) := (k.ml, k.mr);
	if(!autow)
		return (ml, mr);
	if(ml > 0)
		ml = max(0, ml - (lx - cx));
	if(mr > 0)
		mr = max(0, mr - (cx + cw - rx));
	# a margin on the line-end side, with no float there and one at the
	# start, runs off the end: the box goes beside the float, its
	# content as narrow as it must be (floats-wrap-bfc-with-margin-003's
	# case C, as Gecko, WebKit and Blink have it)
	if(!rtl && mr > 0 && rx == cx + cw && lx > cx)
		mr = max(0, min(mr, rx - lx - ml - hextra(k)));
	else if(rtl && ml > 0 && lx == cx && rx < cx + cw)
		ml = max(0, min(ml, rx - lx - mr - hextra(k)));
	return (ml, mr);
}

# the room beside the floats an auto-width box needs: its margins, or
# as much as negative ones widen it by, on either side, as Blink has it
# (floats-wrap-bfc-with-margin-001; -006.tentative, which wants a
# negative margin away from the float not counted, Blink fails too)
sideneed(k: ref Box, eml, emr: int): int
{
	need := eml + emr;
	if(need < 0)
		need = -need;
	# and its own borders and padding: a border box cannot be narrower,
	# so where the room is narrower still it moves down past the floats
	# (column-scroll-marker-001's reference: a flow-root after floats
	# that fill the line)
	if((w := eml + emr + hextra(k)) > need)
		need = w;
	return need;
}

rootinsets(root: ref Box, width, height: int)
{
	st := root.st;
	if(st.position == Style->Prelative) {
		relative(root, width, height);
		return;
	}
	if(!isoof(root))
		return;
	if(st.left.kind != Style->Lauto)
		root.x = res(st.left, width) + root.ml;
	else if(st.right.kind != Style->Lauto)
		root.x = width - res(st.right, width) - root.mr - root.w;
	if(st.top.kind != Style->Lauto)
		root.y = res(st.top, height) + root.mt;
	else if(st.bottom.kind != Style->Lauto)
		root.y = height - res(st.bottom, height) - root.mb - root.h;
}

# An orthogonal flow root's size: its content laid out across in an
# inline size of its own (Writing Modes 3 §7.3.1): its specified one,
# else fit-content in the containing block's height if that is
# definite, else in the initial containing block's.  Its shell is as
# wide as the content is tall, as tall as it is wide.
orthc: list of (ref Box, int, int, int, int, int);	# (shell, inline size available, cbh, forced, w, h) this layout

orthsize(b: ref Box, cbw, cbh: int): (int, int)
{
	in := b.orth;
	a := cbh;
	forced := 0;
	if(b == stretchbox && stretchbh >= 0) {
		a = stretchbh;
		forced = 1;
	} else if((p := b.parent) != nil && p.kind == Kflex && p.st.flexdir < 2 && p.st.flexbalance &&
	   p.st.flexwrap != 0 && p.st.flexlines > 1 && (a >= 0 || p.st.height.kind == Style->Lpx && p.st.height.pct == 0.0)) {
		if(a < 0)
			a = ir(p.st.height.px) - p.st.borderbox * vextra(p);
		# a balance's lines share the container's height: each its
		# items' room across (balance-available-size-002)
		g := 0;
		if(p.st.rowgap.kind == Style->Lpx)
			g = res(p.st.rowgap, a);
		a = (a - g * (p.st.flexlines - 1)) / p.st.flexlines;
	}
	if(a < 0)
		a = layvh;
	# measured for its content's width: its own width (its inner box's
	# height) aside
	if(b == nowidth)
		forced |= 2;
	for(l := orthc; l != nil; l = tl l) {
		(sb, sa, sc, sf, w, h) := hd l;
		if(sb == b && sa == a && sc == cbw && sf == forced)
			return (w, h);
	}
	# an absolute whose left and right are given: its width, the
	# block size its content's percentages see (intrinsic-percent-replaced-008)
	bs := -1;
	if(cbw >= 0 && isoof(b) && b.st.width.kind == Style->Lauto &&
	   b.st.left.kind != Style->Lauto && b.st.right.kind != Style->Lauto)
		bs = max(0, cbw - res(b.st.left, cbw) - res(b.st.right, cbw) - b.ml - b.mr);
	if(forced & 2) {
		oh := in.st.height;
		in.st = ref *in.st;
		in.st.height = St.new().height;
		orthlay(in, a, cbw, forced & 1, -1);
		in.st = ref *in.st;	# (turned over by now, perhaps)
		in.st.height = oh;
	} else
		orthlay(in, a, cbw, forced & 1, bs);
	orthc = (b, a, cbw, forced, in.h, in.w) :: orthc;
	return (in.h, in.w);
}

# whether the subtree being laid out is to be turned over (mirror)
turning := 0;
# whether it is laid out across, its lines vertical (orthlay): a vertical
# root, with no shell, is laid out as it stands
vlines := 0;

# a box's baseline from its top where it has none of its own: its
# bottom, or in a vertical line's central baseline its middle
# (baseline-synthesis-004, synthesize-vrl-baseline)
synthbase(k: ref Box): int
{
	if(vlines && vert(k.st.wmode) && k.st.torient != 2 && k.st.wmode != Style->WMsrl && k.st.wmode != Style->WMslr)
		return k.h / 2;
	return k.h;
}

# how far a vertical line's baseline is above a font's alphabetic one:
# its central baseline, but for sideways text (Writing Modes 4 4.2,
# dominant-baseline: auto; grid-self-baseline-changes-grid-area-size-007)
central(b: ref Box, f: ref Typeface): real
{
	if(b == nil || !vlines || !vert(b.st.wmode) || b.st.torient == 2 || b.st.wmode == Style->WMsrl || b.st.wmode == Style->WMslr)
		return 0.0;
	return real ((ir(f.ascent) - ir(f.descent)) / 2);	# (whole pixels: stretch-obeys-min-max-002)
}

# b's lines, laid out in a subtree to be turned over, have their glyphs
# turned cw (vertical-lr's; vertical-rl's inside it is not turned over,
# xposekids): their over side is where their under side will be
# (fragmetrics)
turnedlines(b: ref Box): int
{
	return turning && b != nil && b.st.wmode == Style->WMvlr;
}

orthlay(in: ref Box, a, cbh, forced, bs: int)
{
	unmirror(in);
	(oturn, ovl) := (turning, vlines);
	turning = in.st.wmode == Style->WMvlr || in.st.wmode == Style->WMslr;
	vlines = vert(in.st.wmode);
	(osb, osh, onw, oas, opc) := (stretchbox, stretchbh, nowidth, asauto, pcth);
	(stretchbox, stretchbh, nowidth, asauto) = (nil, -1, nil, nil);
	(otf, oef, oqt, oqb) := (topfrac, endfrac, quirktop, quirkbot);
	# its margins' and padding's percentages of its containing block's
	# inline size, in that block's writing mode (percentage-padding-003)
	if(cbh >= 0)
		edges(in, cbh);
	else
		edges(in, a);
	if(forced)
		in.w = a;
	else if(specw(in, in.st.width, a) >= 0)
		sizew(in, a, cbh);
	else {
		pcth = cbh;
		opb := pcthbox;
		opv := pcthval;
		if(bs >= 0) {
			pcthbox = in;
			pcthval = max(0, bs - vextra(in));
		}
		(mn, mx) := intrinsic(in);
		(pcthbox, pcthval) = (opb, opv);
		pcth = opc;
		# shrink to fit, its min and max of the space there is
		in.w = clampw(in, fit(mn, mx, a), a);
	}
	w := in.w;
	l := ref L(layvw, layvh, in, nil);
	(oim, oimh) := (imposed, imposedh);
	if(bs >= 0) {
		# its height (its parent's width) is the stretched one, for
		# what is inside too
		imposed = in;
		imposedh = bs;
	}
	layblock(l, in, a, cbh, ref Fctx(nil, nil, nil, nil), 0, 0);
	(imposed, imposedh) = (oim, oimh);
	if(in.kind != Ktable || in.w < w)
		in.w = w;	# (a table is never narrower than its columns)
	(in.x, in.y) = (0, 0);
	positioned(l, in);
	for(p := l.pending; p != nil; p = tl p)
		layabs(l, hd p, in, Rect((0, 0), (in.w, in.h)));
	if(bs >= 0 && (in.kind != Ktable || bs > in.h))
		in.h = bs;	# stretched across (a grid's or flex line's); a table not below its columns
	(stretchbox, stretchbh, nowidth, asauto, pcth) = (osb, osh, onw, oas, opc);
	(topfrac, endfrac, quirktop, quirkbot) = (otf, oef, oqt, oqb);
	(turning, vlines) = (oturn, ovl);
	if(in.st.wmode == Style->WMvlr || in.st.wmode == Style->WMslr) {
		mirror(in);
		mirrored = in :: mirrored;
	}
}

# vertical-lr's blocks and lines go left to right: laid out from the
# top as vertical-rl's, then turned over in the block axis, each box
# within its parent, its top and bottom edges changing places, its
# glyphs left as they are
mirrored: list of ref Box;	# laid out and turned over

unmirror(in: ref Box)
{
	r: list of ref Box;
	found := 0;
	for(l := mirrored; l != nil; l = tl l)
		if(hd l == in)
			found = 1;
		else
			r = hd l :: r;
	if(found) {
		mirrored = r;
		mirror(in);
	}
}

mirror(b: ref Box)
{
	st := ref *b.st;
	(st.bst, st.bsb) = (b.st.bsb, b.st.bst);
	(st.bct, st.bcb) = (b.st.bcb, b.st.bct);
	(st.bt, st.bb) = (b.st.bb, b.st.bt);
	(st.rtl, st.rtr, st.rbr, st.rbl) = (b.st.rbl, b.st.rbr, b.st.rtr, b.st.rtl);
	if(b.st.bkeep != nil) {
		k := b.st.bkeep;
		st.bkeep = array[] of {k[2], k[1], k[0], k[3], k[6], k[5], k[4], k[7]};
	}
	b.st = st;
	(b.bt, b.bb) = (b.bb, b.bt);
	(b.pt, b.pb) = (b.pb, b.pt);
	(b.mt, b.mb) = (b.mb, b.mt);
	if(b.orth != nil)
		return;
	for(i := 0; i < len b.kids; i++) {
		# (atomic inlines are turned over with their lines' fragments)
		k := b.kids[i];
		if(k.inl && k.kind != Kinline && k.kind != Ktext && !isabs(k))
			continue;
		if(!isabs(k) && !k.inl)
			k.y = b.h - k.y - k.h;
		if(k.orth == nil && k.st.xposed && vert(k.st.wmode) && !lrmode(k.st.wmode) && k.kind != Kinline && k.kind != Ktext)
			continue;	# vertical-rl inside: laid out as it is drawn, only moved
		mirror(k);
	}
	for(pl := b.pos; pl != nil; pl = tl pl)
		(hd pl).y = b.h - (hd pl).y - (hd pl).h;
	for(i = 0; i < len b.lines; i++) {
		ln := b.lines[i];
		ln.y = b.h - ln.y - ln.h;
		for(j := 0; j < len ln.frags; j++) {
			f := ln.frags[j];
			ny := b.h - f.y - f.h;
			f.base += ny - f.y;
			f.y = ny;
			if(f.kind == Fatomic && f.box != nil) {
				f.box.y = b.h - f.box.y - f.box.h;
				mirror(f.box);
			}
		}
	}
}

# once laid out: each shell's content laid out again at the size the
# shell came to, if its last layout was another
orthfinal(b: ref Box)
{
	if(b.orth != nil) {
		in := b.orth;
		ch := b.h - vextra(b);
		if(in.w != ch || in.h != b.w - hextra(b))
			orthlay(in, ch, b.w - hextra(b), 1, b.w - hextra(b));
		number(in, 1);
		orthfinal(in);
		return;
	}
	for(i := 0; i < len b.kids; i++)
		orthfinal(b.kids[i]);
}

# Scroll containers' offsets (CSSOM View's scrollTop and scrollLeft, a
# user scrolling a panel): the page says where each scroller of a node
# is scrolled to before it lays out (setscrolls), and after layout its
# content -- its children, the positioned boxes it contains, its line
# boxes -- is moved up and left by that much, clamped to its scrollable
# overflow, so painting, hit-testing and boxes' places see it scrolled.
# A positioned box whose containing block is outside the scroller, and
# a fixed one, stay put (Overflow 3 §2.1).  Undone before the next
# layout of the same document, as boxes may be kept for it.
Scrolled: adt {
	box:	ref Box;
	doc:	ref Dom->Doc;
	x, y:	int;
};
scrolledl: list of ref Scrolled;
scrollset: list of (int, int, int);	# node, x, y: for the next lay()

# how far a script has scrolled b across, for the next lay(): where
# text-overflow measures its end from
scrollsetx(b: ref Box): int
{
	# (written vertically, its lines run down: across them is y,
	# text-overflow-scroll-vertical-lr-001)
	v := vert(b.st.wmode);
	if(b.node == 0 || !v && b.st.overflowx == Style->Ovisible || v && b.st.overflowy == Style->Ovisible)
		return 0;
	for(l := scrollset; l != nil; l = tl l) {
		(nd, x, y) := hd l;
		if(nd == b.node) {
			if(v)
				return y;
			return x;
		}
	}
	return 0;
}

setscrolls(l: list of (int, int, int))
{
	scrollset = l;
}

scrollshift(b: ref Box, dx, dy: int)
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k))
			continue;	# moved by its containing block's pos list, if that is b
		k.x += dx;
		k.y += dy;
	}
	for(pl := b.pos; pl != nil; pl = tl pl) {
		(hd pl).x += dx;
		(hd pl).y += dy;
	}
	for(i = 0; i < len b.lines; i++) {
		ln := b.lines[i];
		ln.y += dy;
		if(ln.cutend != 0)
			ln.cutend += dx;
		for(j := 0; j < len ln.frags; j++) {
			f := ln.frags[j];
			f.x += dx;
			f.y += dy;
			if(f.kind == Fatomic && f.box != nil && !iskid(b, f.box)) {
				f.box.x += dx;
				f.box.y += dy;
			}
		}
	}
}

iskid(b, k: ref Box): int
{
	for(i := 0; i < len b.kids; i++)
		if(b.kids[i] == k)
			return 1;
	return 0;
}

unscroll(d: ref Dom->Doc)
{
	keep: list of ref Scrolled;
	for(l := scrolledl; l != nil; l = tl l) {
		s := hd l;
		if(s.doc == d)
			scrollshift(s.box, s.x, s.y);
		else
			keep = s :: keep;
	}
	scrolledl = keep;
}

scrolledof(b: ref Box): ref Scrolled
{
	for(l := scrolledl; l != nil; l = tl l)
		if((hd l).box == b)
			return hd l;
	return nil;
}

# the right and bottom of b's border box, or of its descendants' if
# they reach further and b does not clip them; (ox, oy) is b's parent's
# border box
overflowmax(b: ref Box, ox, oy: int): (int, int)
{
	x := ox + b.x;
	y := oy + b.y;
	if(b.st.translated && b.st.tfs == nil) {	# where it is drawn (position-absolute-scrollable-overflow-zero)
		x += res(b.st.tx, b.w);
		y += res(b.st.ty, b.h);
	}
	(mx, my) := (x + b.w, y + b.h);
	if(b.st.position == Style->Pfixed)
		return (0, 0);
	if(b.clip && b.w == 0 && b.h == 0)
		return (0, 0);	# hidden by line-clamp: ink overflow at most (line-clamp-021)
	if(isscroller(b) || b.clip || b.st.overflowx == Style->Oclip && b.st.overflowy == Style->Oclip)
		return (mx, my);
	return descmax(b, x, y, mx, my);
}

# the least x, y b's content reaches from its border box at ox, oy
overflowmin(b: ref Box, ox, oy: int): (int, int)
{
	x := ox + b.x;
	y := oy + b.y;
	if(b.st.translated && b.st.tfs == nil) {
		x += res(b.st.tx, b.w);
		y += res(b.st.ty, b.h);
	}
	if(b.st.position == Style->Pfixed)
		return (16r3fffffff, 16r3fffffff);	# the viewport's, not its container's
	if(isscroller(b) || b.st.overflowx == Style->Oclip && b.st.overflowy == Style->Oclip)
		return (x, y);
	return descmin(b, x, y, x, y);
}

descmin(b: ref Box, x, y, mx, my: int): (int, int)
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k) || k.kind == Ktext || k.inl)
			continue;
		(ex, ey) := overflowmin(k, x, y);
		if(ex < mx)
			mx = ex;
		if(ey < my)
			my = ey;
	}
	for(i = 0; i < len b.lines; i++) {
		ln := b.lines[i];
		if(y + ln.y < my)
			my = y + ln.y;
		if(ln.cutend != 0 && x + ln.cutend < mx)
			mx = x + ln.cutend;	# (an rtl line's start before text-overflow cut it)
		for(j := 0; j < len ln.frags; j++) {
			f := ln.frags[j];
			if(x + f.x < mx)
				mx = x + f.x;
			if(f.kind == Fatomic && f.box != nil) {
				(ex, ey) := overflowmin(f.box, x, y);
				if(ex < mx)
					mx = ex;
				if(ey < my)
					my = ey;
			}
		}
	}
	return (mx, my);
}

# does b's scroll origin lie at its right, its bottom (an rtl box, a
# reversed flex container: its overflow goes left or up, and it
# scrolls there through negative offsets)
scrollrev(b: ref Box): (int, int)
{
	st := b.st;
	rx := st.dirrtl;
	ry := 0;
	if(b.kind == Kflex) {
		if(st.flexdir == 1)
			rx = !rx;
		else if(st.flexdir == 3)
			ry = 1;
	}
	return (rx, ry);
}

# how far a scroll container with a reversed origin scrolls back from
# it: (x, y), each 0 or less
scrollback(b: ref Box): (int, int)
{
	(rx, ry) := scrollrev(b);
	if(!rx && !ry)
		return (0, 0);
	(sx, sy) := (0, 0);
	if((s := scrolledof(b)) != nil)
		(sx, sy) = (s.x, s.y);
	(mx, my) := descmin(b, sx, sy, b.bl + b.pl, b.bt + b.pt);
	for(pl := b.pos; pl != nil; pl = tl pl) {
		(ex, ey) := overflowmin(hd pl, sx, sy);
		if(ex < mx)
			mx = ex;
		if(ey < my)
			my = ey;
	}
	# a grid's tracks, from its start at the right (Grid 2 §5.3)
	for(gl := gridrecs; gl != nil; gl = tl gl)
		if((hd gl).box == b) {
			g := hd gl;
			if(rx && len g.cw > 0 && (ex := b.w - b.br - b.pr - g.cend) < mx)
				mx = ex;
			break;
		}
	(lx, ly) := (0, 0);
	if(rx && mx < b.bl + b.pl)
		lx = mx - b.bl - b.pl;
	if(ry && my < b.bt + b.pt)
		ly = my - b.bt - b.pt;
	return (lx, ly);
}

# what b's content reaches, from its border box at x, y, at least mx, my
descmax(b: ref Box, x, y, mx, my: int): (int, int)
{
	# a line-clamp container's floats count only to its padding edge
	# (line-clamp-with-floats-010)
	cap := 16r3fffffff;
	if(clampof(b) != 0)
		cap = y + b.h - b.bb;
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k) || k.kind == Ktext || k.inl)
			continue;
		(ex, ey) := overflowmax(k, x, y);
		if(ey > cap && k.st.float != Style->Fnone)
			ey = cap;
		if(ex > mx)
			mx = ex;
		if(ey > my)
			my = ey;
	}
	for(pl := b.pos; pl != nil; pl = tl pl) {
		(ex, ey) := overflowmax(hd pl, x, y);
		if(ex > mx)
			mx = ex;
		if(ey > my)
			my = ey;
	}
	for(i = 0; i < len b.lines; i++) {
		ln := b.lines[i];
		if(y + ln.y + ln.h > my)
			my = y + ln.y + ln.h;
		if(ln.cutend != 0 && x + ln.cutend > mx)
			mx = x + ln.cutend;
		for(j := 0; j < len ln.frags; j++) {
			f := ln.frags[j];
			if(x + f.x + f.w > mx)
				mx = x + f.x + f.w;
			if(f.kind == Fatomic && f.box != nil) {
				(ex, ey) := overflowmax(f.box, x, y);
				if(ex > mx)
					mx = ex;
				if(ey > my)
					my = ey;
			}
		}
	}
	return (mx, my);
}

# a scroller's client size (its padding box) and scroll size (its
# scrollable overflow from its padding box's corner, its end padding
# with it), whatever it is scrolled to
scrollsize(b: ref Box): (int, int, int, int)
{
	cw := b.w - b.bl - b.br;
	ch := b.h - b.bt - b.bb;
	(sx, sy) := (0, 0);
	if((s := scrolledof(b)) != nil)
		(sx, sy) = (s.x, s.y);
	opos := b.pos;
	b.pos = nil;
	(mx, my) := descmax(b, sx, sy, 0, 0);
	b.pos = opos;
	# a grid's scrollable overflow takes in its tracks (Grid 2 §5.3)
	for(gl := gridrecs; gl != nil; gl = tl gl)
		if((hd gl).box == b) {
			g := hd gl;
			if(len g.cw > 0 && b.bl + b.pl + g.cend > mx)
				mx = b.bl + b.pl + g.cend;
			if(len g.rh > 0 && b.bt + b.pt + g.rend > my)
				my = b.bt + b.pt + g.rend;
			break;
		}
	# a multicol box's, its columns: those that overflow it inline
	# (column-scroll-marker-007, scrolled to its last)
	if((mc := mcof(b)) != nil && mc.n > 1 && (e := b.bl + b.pl + mc.n * mc.w + (mc.n - 1) * mc.g) > mx)
		mx = e;
	sw := mx - b.bl + b.pr;
	sh := my - b.bt + b.pb;
	# boxes positioned in it take in their margin boxes, not its end
	# padding, which is the in-flow content's (position-sticky-padding-001)
	for(pl := opos; pl != nil; pl = tl pl) {
		(ex, ey) := overflowmax(hd pl, sx, sy);
		if(ex - b.bl > sw)
			sw = ex - b.bl;
		if(ey - b.bt > sh)
			sh = ey - b.bt;
	}
	if(sw < cw)
		sw = cw;
	if(sh < ch)
		sh = ch;
	return (cw, ch, sw, sh);
}

# scroll b to x, y (clamped); where it is now, or -1s if it is not a
# scroll container
scrollto(b: ref Box, x, y: int): (int, int)
{
	if(b != nil && (in := b.orth) != nil && isscroller(in)) {
		# an orthogonal flow root scrolls its inner box, which is laid
		# out across and painted turned: the page's left and top are
		# its top and right turned a quarter (overflow-auto-005-ref)
		ax, ay: int;
		if(vert(in.st.wmode)) {
			(ax, ay) = scrollto(in, y, -x);
			return (-ay, ax);
		}
		(ax, ay) = scrollto(in, -y, x);
		return (ay, -ax);
	}
	if(b == nil || !isscroller(b) || b.kind == Kinline || b.kind == Ktext)
		return (-1, -1);
	stuckwas := stuck != nil || stuckf != nil;
	inflow();
	# an axis that clips or shows its overflow does not scroll: its offset
	# is 0 (single-axis-overflow-scroll-to-clip, an offset kept from
	# before overflow-y became clip)
	# (visible beside an axis that scrolls is auto: position-sticky-left-002)
	(ox, oy) := (b.st.overflowx, b.st.overflowy);
	if(ox == Style->Oclip || ox == Style->Ovisible && (oy == Style->Ovisible || oy == Style->Oclip))
		x = 0;
	if(oy == Style->Oclip || oy == Style->Ovisible && (ox == Style->Ovisible || ox == Style->Oclip))
		y = 0;
	(cw, ch, sw, sh) := scrollsize(b);
	(rx, ry) := scrollrev(b);
	(lx, ly) := scrollback(b);
	if(rx) {
		# from the right: back to the content's left edge, no further on
		if(x > 0)
			x = 0;
		if(x < lx)
			x = lx;
	} else {
		if(x > sw - cw)
			x = sw - cw;
		if(x < 0)
			x = 0;
	}
	if(ry) {
		if(y > 0)
			y = 0;
		if(y < ly)
			y = ly;
	} else {
		if(y > sh - ch)
			y = sh - ch;
		if(y < 0)
			y = 0;
	}
	s := scrolledof(b);
	if(s == nil && (x != 0 || y != 0)) {
		s = ref Scrolled(b, curdoc, 0, 0);
		scrolledl = s :: scrolledl;
	}
	if(s != nil) {
		scrollshift(b, s.x - x, s.y - y);
		(s.x, s.y) = (x, y);
	}
	if(stuckwas && lastroot != nil && laying == 0)
		restick();
	return (x, y);
}

# where b is scrolled to, its client size and its scroll size
scrollof(b: ref Box): (int, int, int, int, int, int)
{
	if(b != nil && (in := b.orth) != nil && isscroller(in)) {
		(sx, sy, cw, ch, sw, sh) := scrollof(in);
		if(vert(in.st.wmode))
			return (-sy, sx, ch, cw, sh, sw);
		return (sy, -sx, ch, cw, sh, sw);
	}
	if(b == nil || !isscroller(b))
		return (0, 0, 0, 0, 0, 0);
	(sx, sy) := (0, 0);
	if((s := scrolledof(b)) != nil)
		(sx, sy) = (s.x, s.y);
	for(l := stuck; l != nil; l = tl l)
		((hd l).box.x, (hd l).box.y) = ((hd l).flowx, (hd l).flowy);
	(cw, ch, sw, sh) := scrollsize(b);
	(rx, ry) := scrollrev(b);
	(lx, ly) := scrollback(b);
	if(rx)
		sw = cw - lx;	# what lies to its left (a reversed origin's overflow)
	if(ry)
		sh = ch - ly;
	for(l = stuck; l != nil; l = tl l)
		((hd l).box.x, (hd l).box.y) = ((hd l).laidx, (hd l).laidy);
	return (sx, sy, cw, ch, sw, sh);
}

laying := 0;	# in lay(): it sticks them once all are scrolled

applyscrolls(root: ref Box)
{
	laying = 1;
	for(l := scrollset; l != nil; l = tl l) {
		(n, x, y) := hd l;
		for(bl := boxes(root, n); bl != nil; bl = tl bl)
			if(isscroller(hd bl) && (hd bl).kind != Kinline) {
				scrollto(hd bl, x, y);
				break;
			}
	}
	scrollset = nil;
	laying = 0;
}

# A sticky box keeps its place in the flow unless that place is outside
# its scrollport inset by its insets (Position 3 §3.4): the viewport's,
# or its nearest scroll container's padding box as it is scrolled.  The
# page is laid out unscrolled, so in the viewport only a box nearer the
# top than its top inset, or further down than its bottom inset allows,
# moves, and no further than its containing block's content allows.  A
# header with top: 0, and a bar with top: 80px under an 80px header,
# stay where they are (bbc.com/news had its bar 80px low when sticky was
# taken for relative).
stickies(b: ref Box, ox, oy: int, port: ref Rect, vw, vh: int)
{
	x := ox + b.x;
	y := oy + b.y;
	if(port != nil && !isscroller(b))
		for(li := 0; li < len b.lines; li++) {
			fr := b.lines[li].frags;
			# outer boxes first: an inner one sticks from where the
			# outer put it (position-sticky-nested-inline)
			for(depth := 0; depth < 64; depth++) {
				more := 0;
				for(fi := 0; fi < len fr; fi++)
					if(fr[fi].kind == Fspan && fr[fi].box.st.position == Style->Psticky) {
						dd := boxdepth(fr[fi].box, b);
						if(dd == depth)
							stickfrag(b, fr, fi, x, y, port);
						else if(dd > depth)
							more = 1;
					}
				if(!more)
					break;
			}
		}
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		st := k.st;
		if(st.position == Style->Psticky && (!k.inl || k.kind != Kinline && k.kind != Ktext))
			stick(b, k, x, y, port, vw, vh);	# (an atomic inline by its box, which painting places it by)
		kp := port;
		if(isscroller(k) && k.kind != Kinline)
			kp = ref Rect((x + k.x + k.bl + k.pl, y + k.y + k.bt + k.pt), (x + k.x + k.w - k.br - k.pr, y + k.y + k.h - k.bb - k.pb));	# the scrollport less its padding, as Chromium has it (position-sticky-large-top-2)
		stickies(k, x, y, kp, vw, vh);
	}
}

# k, sticky in b (whose border box is at x, y on the page), kept in its
# scrollport inset by its insets, within b's content box (the scrollable
# overflow, when b is the scroll container).  In the viewport (port nil)
# as the page scrolls, by top and bottom (stickscroll); in a scroll
# container, as it is now scrolled, by any.
stick(b, k: ref Box, x, y: int, port: ref Rect, vw, vh: int)
{
	st := k.st;
	if(st.top.kind == Style->Lauto && st.bottom.kind == Style->Lauto &&
	   st.left.kind == Style->Lauto && st.right.kind == Style->Lauto)
		return;
	cb := Rect((x + b.bl + b.pl, y + b.bt + b.pt), (x + b.w - b.br - b.pr, y + b.h - b.bb - b.pb));
	if(k.kind == Kcell || k.kind == Krow) {
		# a cell's or row's containing block is its table
		# (position-sticky-table-td-top)
		(tx, ty) := (x, y);
		t := b;
		while(t != nil && t.kind != Ktable) {
			tx -= t.x;
			ty -= t.y;
			t = t.parent;
		}
		if(t != nil)
			cb = Rect((tx + t.bl + t.pl, ty + t.bt + t.pt), (tx + t.w - t.br - t.pr, ty + t.h - t.bb - t.pb));
	} else if(isscroller(b) && b.kind != Kinline) {
		(sx, sy) := (0, 0);
		if((sc := scrolledof(b)) != nil)
			(sx, sy) = (sc.x, sc.y);
		(cw, ch, sw, sh) := scrollsize(b);
		# (a reversed origin's overflow is to its left or above)
		(rx, ry) := scrollrev(b);
		(lx, ly) := scrollback(b);
		if(rx)
			sw = cw - lx;
		if(ry)
			sh = ch - ly;
		cb = Rect((x + b.bl + lx + b.pl - sx, y + b.bt + ly + b.pt - sy), (x + b.bl + lx - sx + sw - b.pr, y + b.bt + ly - sy + sh - b.pb));
	}
	ky := y + k.y;
	kx := x + k.x;
	# how far it may move each way and stay in its containing block, its
	# margins with it but for auto ones, which only placed it
	# (position-sticky-margins-002)
	(mt, mr, mb, ml) := (k.mt, k.mr, k.mb, k.ml);
	if(st.mt.kind == Style->Lauto)
		mt = 0;
	if(st.mr.kind == Style->Lauto)
		mr = 0;
	if(st.mb.kind == Style->Lauto)
		mb = 0;
	if(st.ml.kind == Style->Lauto)
		ml = 0;
	down := cb.max.y - (ky + k.h + mb);
	up := (ky - mt) - cb.min.y;
	right := cb.max.x - (kx + k.w + mr);
	left := (kx - ml) - cb.min.x;
	s := ref Stuck(k, k.x, k.y, k.x, k.y, y, down, -1, -1, up, k.h, vh, port != nil);
	stuck = s :: stuck;
	if(port == nil) {
		if(st.top.kind != Style->Lauto)
			s.top = res(st.top, vh);
		if(st.bottom.kind != Style->Lauto)
			s.bottom = res(st.bottom, vh);
		stickone(s, 0);
		pr := Rect((0, 0), (vw, vh));
		port = ref pr;
	} else {
		pw := port.max.y - port.min.y;
		d := 0;
		if(st.top.kind != Style->Lauto) {
			t := port.min.y + res(st.top, pw);
			if(ky < t)
				d = t - ky;
		}
		if(st.bottom.kind != Style->Lauto) {
			lim := port.max.y - res(st.bottom, pw);
			if(ky + d + k.h > lim)
				d = lim - (ky + k.h);
		}
		# the containing block bounds the offset, in the direction it
		# moves: a box already out of it stays (position-sticky-bottom-004)
		if(d > 0 && d > down)
			d = max(down, 0);
		if(d < 0 && d < -up)
			d = -max(up, 0);
		k.y += d;
	}
	pw := port.max.x - port.min.x;
	d := 0;
	if(st.left.kind != Style->Lauto) {
		l := port.min.x + res(st.left, pw);
		if(kx < l)
			d = l - kx;
	}
	if(st.right.kind != Style->Lauto) {
		lim := port.max.x - res(st.right, pw);
		if(kx + d + k.w > lim)
			d = lim - (kx + k.w);
	}
	if(d > 0 && d > right)
		d = max(right, 0);
	if(d < 0 && d < -left)
		d = -max(left, 0);
	k.x += d;
	(s.laidx, s.laidy) = (k.x, k.y);
}

# how many boxes are between k and its ancestor b
boxdepth(k, b: ref Box): int
{
	n := 0;
	for(p := k.parent; p != nil && p != b; p = p.parent)
		n++;
	return n;
}

# An inline box sticky in a scroll container: its fragment fr[i] in a
# line of b (whose border box is at x, y) kept in the scrollport inset
# by its insets, within b's content box, and what is in it moved with
# it, as relativeinlines moves them (position-sticky-inline)
stickfrag(b: ref Box, fr: array of ref Frag, i, x, y: int, port: ref Rect)
{
	f := fr[i];
	st := f.box.st;
	# the containing block is the nearest block container's: through the
	# anonymous block its lines are in (position-sticky-inline)
	(cx, cy, c) := (x, y, b);
	while(c.node == 0 && c.kind == Kblock && c.parent != nil) {
		(cx, cy) = (cx - c.x, cy - c.y);
		c = c.parent;
	}
	cb := Rect((cx + c.bl + c.pl, cy + c.bt + c.pt), (cx + c.w - c.br - c.pr, cy + c.h - c.bb - c.pb));
	if(isscroller(c) && c.kind != Kinline) {
		# its scrollable overflow, as scrolled (stick; position-sticky-hyperlink)
		(sx, sy) := (0, 0);
		if((sc := scrolledof(c)) != nil)
			(sx, sy) = (sc.x, sc.y);
		(ccw, cch, sw, sh) := scrollsize(c);
		(rx, ry) := scrollrev(c);
		(lx, ly) := scrollback(c);
		if(rx)
			sw = ccw - lx;
		if(ry)
			sh = cch - ly;
		cb = Rect((cx + c.bl + lx + c.pl - sx, cy + c.bt + ly + c.pt - sy), (cx + c.bl + lx - sx + sw - c.pr, cy + c.bt + ly - sy + sh - c.pb));
	}
	fx := x + f.x;
	fy := y + f.y;
	ph := port.max.y - port.min.y;
	dy := 0;
	if(st.top.kind != Style->Lauto && fy < (t := port.min.y + res(st.top, ph)))
		dy = t - fy;
	if(st.bottom.kind != Style->Lauto && fy + dy + f.h > (lim := port.max.y - res(st.bottom, ph)))
		dy = lim - (fy + f.h);
	down := cb.max.y - (fy + f.h);
	up := fy - cb.min.y;
	if(dy > 0 && dy > down)
		dy = max(down, 0);
	if(dy < 0 && dy < -up)
		dy = -max(up, 0);
	pw := port.max.x - port.min.x;
	dx := 0;
	if(st.left.kind != Style->Lauto && fx < (l := port.min.x + res(st.left, pw)))
		dx = l - fx;
	if(st.right.kind != Style->Lauto && fx + dx + f.w > (rl := port.max.x - res(st.right, pw)))
		dx = rl - (fx + f.w);
	right := cb.max.x - (fx + f.w);
	left := fx - cb.min.x;
	if(dx > 0 && dx > right)
		dx = max(right, 0);
	if(dx < 0 && dx < -left)
		dx = -max(left, 0);
	if(dx == 0 && dy == 0) {
		stuckf = (f, 0, 0) :: stuckf;	# (scrolling sticks it again)
		return;
	}
	(x0, x1) := (f.x, f.x + f.w);
	for(k := 0; k < len fr; k++) {
		g := fr[k];
		if(g != f && (g.box == nil || !inbox(g.box, f.box)) && !(g.kind != Fspan && g.x >= x0 && g.x + g.w <= x1))
			continue;
		if(g != f && g.kind == Fspan && !inbox(g.box, f.box))
			continue;
		shiftfrag(g, dx, dy);
		stuckf = (g, dx, dy) :: stuckf;
	}
	# the absolutely positioned boxes it holds go with it
	# (position-sticky-nested-inline)
	if(f.first)
		for(al := absicbs; al != nil; al = tl al) {
			(ak, ag) := hd al;
			if(inbox(ag, f.box)) {
				(ak.x, ak.y) = (ak.x + dx, ak.y + dy);
				stucka = (ak, dx, dy) :: stucka;
			}
		}
}

stucka: list of (ref Box, int, int);	# absolutely positioned boxes stickfrag moved with their inline box

stuckf: list of (ref Frag, int, int);	# inline fragments stickfrag moved, and by how much

# Sticky boxes, as laid out.  Those in the viewport, for painting: as
# the page scrolls each keeps its top or bottom inset in the viewport,
# within its containing block (Position 3 §3.4).  BBC's header (sticky,
# top 0) scrolled away, but for its menu button.  Painting moves them
# for its scroll position and puts them back after, so layout and
# hit-testing see the page as it is unscrolled.  Those in a scroll
# container are stuck again when it scrolls (restick).
Stuck: adt {
	box:	ref Box;
	flowx, flowy:	int;	# its place in the flow
	laidx, laidy:	int;	# its place as laid out (the page unscrolled)
	py:	int;	# its parent's border box's y on the page
	room:	int;	# how far down its containing block lets it go
	top:	int;	# its top inset (-1: auto), in the viewport
	bottom:	int;	# its bottom inset (-1: auto), in the viewport
	up:	int;	# how far up its containing block lets it go
	h:	int;
	vh:	int;	# the viewport's height
	inner:	int;	# in a scroll container: not moved as the page scrolls
};

stuck: list of ref Stuck;
lastroot: ref Box;	# the tree last laid out, and its viewport
lastvw, lastvh: int;

stickone(s: ref Stuck, sy: int)
{
	if(s.inner || s.top < 0 && s.bottom < 0)
		return;
	d := 0;
	if(s.top >= 0) {
		d = sy + s.top - (s.py + s.flowy);
		if(d < 0)
			d = 0;
	}
	if(s.bottom >= 0) {
		lim := sy + s.vh - s.bottom;
		if(s.py + s.flowy + d + s.h > lim)
			d = lim - (s.py + s.flowy + s.h);
	}
	if(d > s.room)
		d = s.room;
	if(d < -s.up)
		d = -s.up;
	if(d > 0 && s.room < 0 || d < 0 && s.up < 0)
		d = 0;
	s.box.y = s.flowy + d;
}

stickscroll(sy: int)
{
	for(l := stuck; l != nil; l = tl l)
		stickone(hd l, sy);
}

# the sticky boxes put back in the flow, as scrollable overflow and
# scrolling see them
inflow()
{
	for(l := stuck; l != nil; l = tl l)
		((hd l).box.x, (hd l).box.y) = ((hd l).flowx, (hd l).flowy);
	stuck = nil;
	for(; stuckf != nil; stuckf = tl stuckf) {
		(g, dx, dy) := hd stuckf;
		shiftfrag(g, -dx, -dy);
	}
	for(; stucka != nil; stucka = tl stucka) {
		(ak, dx, dy) := hd stucka;
		(ak.x, ak.y) = (ak.x - dx, ak.y - dy);
	}
}

# a scroll container scrolled: the sticky boxes stuck again
restick()
{
	inflow();
	if(lastroot != nil)
		stickies(lastroot, 0, 0, nil, lastvw, lastvh);
}

unstick()
{
	for(l := stuck; l != nil; l = tl l)
		((hd l).box.x, (hd l).box.y) = ((hd l).laidx, (hd l).laidy);
}

# Give every box its place in tree order (flex items in order-modified
# order, as their container sorted them), which decides the painting
# order of layers with equal z-index whatever path collects them.
number(b: ref Box, n: int): int
{
	b.seq = n++;
	for(i := 0; i < len b.kids; i++)
		n = number(b.kids[i], n);
	for(pl := b.pos; pl != nil; pl = tl pl)
		if((hd pl).seq == 0)
			n = number(hd pl, n);
	return n;
}

ir(x: real): int
{
	n := int x;	# rounds, halves away from zero
	if(x < 0.0 && real n - x == -0.5)
		n++;	# a browser's are up, -2.5 to -2 (pixel snapping: flexbox-justify-content-horiz-003)
	return n;
}

# A percentage width, truncated: browsers keep the fraction (to 1/64
# px) and snap only when painting, so six floats of 16.667% fill 1024px;
# rounded, they make 1026 and the last wraps (python.org's network bar).
# Truncated, they fit with the remainder to spare.
floorres(v: Len, basis: int): int
{
	f := v.resolve(real basis);
	w := int f;	# (rounds)
	if(real w > f)
		w--;
	return w;
}

res(v: Len, basis: int): int
{
	return ir(v.resolve(real basis));
}

# the fraction margin m, of length v, was rounded by: none when it is
# not that length's (auto, or set by the layout)
mfrac(v: Len, m: int, basis: int): real
{
	if(v.kind == Style->Lauto)
		return 0.0;
	r := v.resolve(real basis);
	if(ir(r) != m)
		return 0.0;
	return r - real m;
}

# used padding, borders and margins (auto margins as 0, for now)
edges(b: ref Box, cbw: int)
{
	st := b.st;
	b.clip = 0;
	b.bt = st.bt;
	b.br = st.br;
	b.bb = st.bb;
	b.bl = st.bl;
	b.pt = res(st.pt, cbw);
	b.pr = res(st.pr, cbw);
	b.pb = res(st.pb, cbw);
	b.pl = res(st.pl, cbw);
	if(b.pt < 0 || b.pr < 0 || b.pb < 0 || b.pl < 0)
		(b.pt, b.pr, b.pb, b.pl) = (max(b.pt, 0), max(b.pr, 0), max(b.pb, 0), max(b.pl, 0));	# a calc() of a percentage of 0 can go below: padding cannot (tables/tentative/padding-percentage)
	if(b.kind == Ktable && st.collapse) {
		b.pt = b.pr = b.pb = b.pl = 0;	# no padding in the collapsing model (§17.6.2)
		# and its borders are the outer halves of the collapsed ones,
		# so that a specified width is the grid's, line to line
		t := tgrid(curdoc, b);
		if(t.tb != nil)
			tablehalves(t, b);
	}
	b.mt = res(st.mt, cbw);
	b.mr = res(st.mr, cbw);
	b.mb = res(st.mb, cbw);
	b.ml = res(st.ml, cbw);
	if(b.kind == Kinline || b.kind == Ktext) {
		# vertical margins of inline boxes have no effect on layout
		b.mt = b.mb = 0;
	}
	if(b.kind == Kcell || b.kind == Krow || isrowgroup(b) || iscolumn(b))
		b.mt = b.mr = b.mb = b.ml = 0;	# margins do not apply to internal table boxes (§8.3; margin-applies-to-007)
}

hextra(b: ref Box): int
{
	return b.bl + b.br + b.pl + b.pr;
}

vextra(b: ref Box): int
{
	return b.bt + b.bb + b.pt + b.pb;
}

# a specified width as a border-box width, or -1 for auto
specw(b: ref Box, v: Len, cbw: int): int
{
	if(zlen(v)) {
		w := specw(b, Len(v.kind, 0.0, 0.0, nil), cbw);
		if(w < 0)
			return w;
		return zapply(b, v, w);
	}
	case v.kind {
	Style->Lpx or Style->Lcalc =>
		if(cbw < 0 && v.kind == Style->Lpx && v.pct != 0.0)
			return -1;
		w := res(v, cbw);
		if(v.kind == Style->Lpx && v.pct != 0.0)
			w = floorres(v, cbw);
		if(!b.st.borderbox)
			w += hextra(b);
		return w;
	Style->Lmin or Style->Lmax or Style->Lfit =>
		if(b == nowidth)
			return -1;	# being measured for this very keyword: it does not bound itself
		(mn, mx) := intrinsic(b);	# margin-box widths: the keywords name the border box
		if(b.st.width.kind == Style->Lpx || b.st.width.kind == Style->Lcalc) {
			# a min or max keyword beside a definite width: the
			# content's size, not the width's (fit-content-length-percentage-007)
			onw := nowidth;
			nowidth = b;
			(mn, mx) = intrinsic1(b);
			nowidth = onw;
		}
		mg := mgs(b);
		case v.kind {
		Style->Lmin => return mn - mg;
		Style->Lmax => return mx - mg;
		}
		avail := cbw;
		if(v.px != 0.0 || v.pct != 0.0) {
			# fit-content(<length-percentage>): the argument stands in
			# for the available space (Sizing 3 §4.1), the margin
			# box's, so the margins, borders and padding come out of
			# it whatever the box-sizing
			# (fit-content-length-percentage-margins-001, -box-sizing-001)
			if(cbw < 0 && v.pct != 0.0)
				return -1;
			avail = ir(v.px + v.pct * real cbw / 100.0);
		}
		return fit(mn, mx, avail) - mg;
	Style->Lstretch =>
		if(v.e != nil) {
			# stretch(<length-percentage>): the margin box is the argument
			if(cbw < 0 && exprpct(v.e))
				return -1;
			w := res(Len(Style->Lcalc, 0.0, 0.0, v.e), cbw) - b.ml - b.mr;
			if(w < hextra(b))
				w = hextra(b);	# the border box not below its padding
			return w;
		}
		if(cbw < 0)
			return -1;
		return cbw - b.ml - b.mr;	# the stretch-fit size (Sizing 4 §3)
	}
	return -1;
}

# a table row with a height of its own
rowspec2(row: ref Box): int
{
	return row.st.height.kind != Style->Lauto;
}

Jxunit: con 1024;	# a Frag's jx is in 1/1024 px

# what a box's given height, sh pixels, was rounded by: 62.5px, or 75%
# of 70, is a half (flexbox-overflow-vert-001-ref)
spechfrac(b: ref Box, cbh, sh: int): real
{
	v := b.st.height;
	if(v.kind != Style->Lpx && v.kind != Style->Lcalc || cbh < 0 && (v.kind == Style->Lcalc || v.pct != 0.0))
		return 0.0;
	r := v.resolve(real cbh);
	if(!b.st.borderbox)
		r += real vextra(b);
	f := r - real sh;
	if(f <= -1.0 || f >= 1.0)
		return 0.0;
	return f;
}

spech(b: ref Box, v: Len, cbh: int): int
{
	case v.kind {
	Style->Lpx or Style->Lcalc =>
		if(cbh < 0 && (v.kind == Style->Lcalc || v.pct != 0.0))
			return -1;
		h := res(v, cbh);
		if(!b.st.borderbox)
			h += vextra(b);
		return h;
	Style->Lstretch =>
		if(v.e != nil) {
			if(cbh < 0 && exprpct(v.e))
				return -1;
			h := res(Len(Style->Lcalc, 0.0, 0.0, v.e), cbh) - b.mt - b.mb;	# (the function's basis less the margins whatever they adjoin: stretch-function-flex-container-001)
			if(h < vextra(b))
				h = vextra(b);
			return h;
		}
		if(cbh < 0)
			return -1;
		(smt, smb) := stretchmargins(b);
		return cbh - smt - smb;
	}
	return -1;
}

# the margins a stretched block height leaves room for: one that would
# collapse with its parent's edge (no border or padding between, the
# parent no formatting context root) counts as none, whatever the
# parent's height (csswg-drafts#11044; stretch/block-height-006)
stretchmargins(b: ref Box): (int, int)
{
	(mt, mb) := (b.mt, b.mb);
	p := b.parent;
	if(p == nil || p.kind != Kblock || p.inl || isbfc(p) || isoof(b) || !isblocklevel(b))
		return (mt, mb);
	first, last: ref Box;
	for(i := 0; i < len p.kids; i++) {
		k := p.kids[i];
		if(isoof(k) || k.kind == Ktext)
			continue;
		if(first == nil)
			first = k;
		last = k;
	}
	if(first == b && p.bt + p.pt == 0)
		mt = 0;
	if(last == b && p.bb + p.pb == 0)
		mb = 0;
	return (mt, mb);
}

# whether a calculation needs its basis
exprpct(e: ref Style->Expr): int
{
	if(e == nil || e.op == 'z')
		return 0;	# (calc-size's: size is its own basis)
	if(e.op == 'n')
		return e.pct != 0.0;
	for(i := 0; i < len e.kids; i++)
		if(exprpct(e.kids[i]))
			return 1;
	return 0;
}

# calc-size(<keyword>, <calculation>): its basis is the kind, the
# calculation a 'z' expression
zlen(l: Style->Len): int
{
	return l.e != nil && l.e.op == 'z' &&
		(l.kind == Style->Lauto || l.kind == Style->Lmin || l.kind == Style->Lmax || l.kind == Style->Lfit);
}

# the calculation of calc-size l at the border box w: size is the box
# box-sizing names
zapply(b: ref Box, l: Style->Len, w: int): int
{
	return zapply1(l, w, hextra(b), b.st.borderbox);
}

zapplyv(b: ref Box, l: Style->Len, h: int): int
{
	return zapply1(l, h, vextra(b), b.st.borderbox);
}

zapply1(l: Style->Len, w, extra, borderbox: int): int
{
	ex := 0;
	if(!borderbox)
		ex = extra;
	r: int;
	if(l.e.kids != nil)
		r = ir(Len(Style->Lcalc, 0.0, 0.0, l.e.kids[0]).resolve(real (w - ex))) + ex;	# not linear in size: the calculation, size its percentage basis
	else
		r = ir(l.e.pct * real (w - ex) + l.e.px) + ex;
	if(r < extra)
		r = extra;
	return r;
}

# display: list-item, block or inline
islistitem(st: ref St): int
{
	return st.display == Style->Dlistitem || st.inlineli;
}

# stretch(<length>), which needs no basis
stretchlen(l: Style->Len): int
{
	return l.kind == Style->Lstretch && l.e != nil && !exprpct(l.e);
}

# stretch, the keyword (not stretch(<length-percentage>), a definite size)
stretchkw(l: Style->Len): int
{
	return l.kind == Style->Lstretch && l.e == nil;
}

fit(mn, mx, avail: int): int
{
	w := avail;
	if(w > mx)
		w = mx;
	if(w < mn)
		w = mn;
	return w;
}

# Clamp a border-box width by min-width and max-width.
# min-height and max-height transferred through the aspect ratio bound
# the width (Sizing 4 §5.2.1); the explicit min-width and max-width,
# applied after, still win
transferw(b: ref Box, w, cbh: int): int
{
	st := b.st;
	if(st.aspect <= 0.0 || b.kind == Kreplaced && b.orth == nil)
		return w;
	if(st.maxheight.kind != Style->Lnone && (mh := spech(b, st.maxheight, cbh)) >= 0 && (mw := ratiow(b, mh)) >= 0 && w > mw) {
		if(st.minwidth.kind == Style->Lauto && st.width.kind == Style->Lauto && !isscroller(b)) {
			# not below the automatic minimum of an auto width, the content's (Sizing 4 §5.2.2)
			noratio = b;
			(mn, nil) := intrinsic1(b);
			noratio = nil;
			mn -= mgs(b);
			if(mn > mw)
				mw = mn;
		}
		if(w > mw)
			w = mw;
	}
	if((nh := spech(b, st.minheight, cbh)) > 0 && (nw := ratiow(b, nh)) >= 0 && w < nw)
		w = nw;
	return w;
}

# w within the min- and max-height through b's ratio, as a width
ratiobound(b: ref Box, w, cbh: int): int
{
	st := b.st;
	if(st.maxheight.kind != Style->Lnone && (mh := spech(b, st.maxheight, cbh)) >= 0 && (mw := ratiow(b, mh)) >= 0 && w > mw)
		w = mw;
	if((nh := spech(b, st.minheight, cbh)) > 0 && (nw := ratiow(b, nh)) >= 0 && w < nw)
		w = nw;
	return w;
}

# h within the min- and max-width through b's ratio, as a height
ratioboundh(b: ref Box, h, cbw: int): int
{
	st := b.st;
	if(st.maxwidth.kind != Style->Lnone && (mw := specw(b, st.maxwidth, cbw)) >= 0 && (mh := ratioh(b, mw)) >= 0 && h > mh)
		h = mh;
	if(st.minwidth.kind != Style->Lauto && (nw := specw(b, st.minwidth, cbw)) > 0 && (nh := ratioh(b, nw)) >= 0 && h < nh)
		h = nh;
	return h;
}

clampw(b: ref Box, w, cbw: int): int
{
	if(b.kind == Kreplaced && b.st.width.kind == Style->Lauto && b.st.height.kind != Style->Lauto &&
	   (b.st.minwidth.kind == Style->Lmin || b.st.minwidth.kind == Style->Lmax) && plainlen(b.st.maxwidth) && aspect(b, b.iw, b.ih) > 0.0)
		return max(w, hextra(b));	# its content size, its ratio's from its height, is its min-width and wins over the max-width (replacedsize; replaced-aspect-ratio-stretch-fit-003)
	if(b.st.maxwidth.kind != Style->Lnone) {
		mx := specw(b, b.st.maxwidth, cbw);
		if(mx >= 0 && w > mx)
			w = mx;
	}
	mn := specw(b, b.st.minwidth, cbw);
	if(mn >= 0 && w < mn)
		w = mn;
	if(w < hextra(b))
		w = hextra(b);
	return w;
}

# whether b's max-height makes it shorter than the content height h:
# the last child's margin then stays inside it (max-height-separates-margin)
maxcuts(b: ref Box, h, cbh: int): int
{
	if(b.st.maxheight.kind == Style->Lnone)
		return 0;
	mx := spech(b, b.st.maxheight, cbh);
	return mx >= 0 && h > mx - vextra(b);
}

clamph(b: ref Box, h, cbh: int): int
{
	if(b.parent != nil && !isabs(b) && quirkpass(b.parent) && !(b.st.height.pct != 0.0 || b.st.height.kind == Style->Lcalc))
		cbh = -1;	# the quirk is for a percentage height: min- and max-height alone do not take it (whatwg/quirks#95)
	if(b.st.maxheight.kind != Style->Lnone && b.kind != Kcell) {	# a cell takes none, as Blink has it (table-cell-overflow-explicit-height-002)
		mx := spech(b, b.st.maxheight, cbh);
		if(mx >= 0 && h > mx)
			h = mx;
	}
	mn := spech(b, b.st.minheight, minbasis(b.st.minheight, cbh));
	if(mn >= 0 && h < mn)
		h = mn;
	if(b.kind == Kreplaced && b.svg && b.orth == nil && (contentkw(b.st.maxheight) || contentkw(b.st.minheight))) {
		# with no ratio its min- and max-content heights are its
		# natural one (svg-no-ar-max-height-min-content, -min-height-)
		(iw, ih) := natsize(b);
		if(ih > 0 && aspect(b, iw, ih) <= 0.0) {
			kh := ih + vextra(b);
			if(contentkw(b.st.maxheight) && h > kh)
				h = kh;
			if(contentkw(b.st.minheight) && h < kh)
				h = kh;
		}
	}
	if(h < vextra(b))
		h = vextra(b);
	return h;
}

# a min-height's percentages of an indefinite height are 0, its lengths
# kept (calc-min-height-block-1)
minbasis(v: Len, cbh: int): int
{
	if(cbh < 0 && (v.kind == Style->Lpx && v.pct != 0.0 || v.kind == Style->Lcalc))
		return 0;
	return cbh;
}

# a scroll container (overflow other than visible or clip): its
# automatic minimum size is 0 (Sizing 3 §5.1)
isscroller(b: ref Box): int
{
	return b.st.overflowx != Style->Ovisible && b.st.overflowx != Style->Oclip ||
		b.st.overflowy != Style->Ovisible && b.st.overflowy != Style->Oclip;
}

# aspect-ratio (Sizing 4 §5): a non-replaced box with a preferred ratio
# and one size definite takes the other from it.  The ratio is of the
# box box-sizing names.  Border-box sizes in and out; -1 without a ratio.
ratiow(b: ref Box, h: int): int
{
	if(b.st.aspect <= 0.0 || b.kind == Kreplaced && b.orth == nil)
		return -1;	# (a replaced element's ratio is its own; an orthogonal box's shell has the element's)
	if(b.st.borderbox && !b.st.aspectauto)
		return ir(real h * b.st.aspect);
	return ir(real (h - vextra(b)) * b.st.aspect) + hextra(b);
}

# the width transferred from a definite height h (a border box)
# through the ratio: no less than the content's min-content width
# unless min-width says so or the box scrolls (the automatic minimum,
# Sizing 4 §5.2.2); -1 without a ratio
noratio: ref Box;	# being measured without its ratio
transferred(b: ref Box, h: int): int
{
	w := ratiow(b, h);
	if(w >= 0 && b.st.minwidth.kind == Style->Lauto && !isscroller(b)) {
		noratio = b;
		(opb, opv) := (pcthbox, pcthval);
		if(pcthbox != b) {
			# its content measured at the height it is given: what
			# their percentage heights see (intrinsic-percent-replaced-027)
			pcthbox = b;
			pcthval = h - vextra(b);
			if(pcthval < 0)
				pcthval = 0;
		}
		(mn, nil) := intrinsic1(b);
		(pcthbox, pcthval) = (opb, opv);
		noratio = nil;
		mn -= mgs(b);
		if(zlen(b.st.minwidth))
			mn = zapply(b, b.st.minwidth, mn);	# min-width: calc-size(auto, ...): of the automatic minimum (calc-size-aspect-ratio-004)
		if(mn > w)
			w = mn;
	}
	return w;
}

ratioh(b: ref Box, w: int): int
{
	if(b.st.aspect <= 0.0 || b.kind == Kreplaced && b.orth == nil)
		return -1;	# (a replaced element's ratio is its own; an orthogonal box's shell has the element's)
	h: int;
	if(b.st.borderbox && !b.st.aspectauto)
		h = ir(real w / b.st.aspect);
	else
		h = ir(real (w - hextra(b)) / b.st.aspect) + vextra(b);
	return h;
}

# Does b establish a new block formatting context?
isbfc(b: ref Box): int
{
	st := b.st;
	if(b.inl || b.kind != Kblock)
		return 1;
	if(st.float != Style->Fnone || st.position == Style->Pabsolute || st.position == Style->Pfixed)
		return 1;
	# (overflow: clip is not a formatting context of its own, Overflow 3
	# §3.1; line-clamp-with-floats-005's reference)
	if(st.overflowx != Style->Ovisible && st.overflowx != Style->Oclip ||
	   st.overflowy != Style->Ovisible && st.overflowy != Style->Oclip)
		return 1;
	# layout or paint containment makes an independent formatting
	# context (Contain 2 §3.2, 3.4), and a query container has layout
	# containment: Bootstrap's .bd-toc, container-type: inline-size,
	# kept its button's margin (Charon let it through, 8px short)
	if(st.contain & (Style->CTlayout | Style->CTpaint) || st.cqtype != 0)
		return 1;
	if(st.colcount > 0 || st.colwidth.kind != Style->Lauto)
		return 1;	# a multicol container (Multicol 1 §2)
	# a -webkit-box, and a line-clamp container, holds its content's
	# margins (Overflow 4 §4.1; line-clamp-auto-027)
	if(st.wbox & Style->WBbox || st.clamp != 0 && st.wbox & Style->WBclamp)
		return 1;
	case st.display {
	Style->Dflowroot or Style->Dtablecell or Style->Dtablecaption or Style->Dinlineblock =>
		return 1;
	Style->Dlistitem =>
		return st.inlineli == 2;	# flow-root list-item (display-flow-root-list-item-001)
	}
	return 0;
}

# The used width of a block-level box in a containing block cbw wide
# (CSS 2.2 §10.3.3): auto fills, auto margins centre.
sizew(b: ref Box, cbw, cbh: int)
{
	opcth := pcth;
	pcth = cbh;	# what percentage heights inside see, should its contents be measured
	sizew1(b, cbw, cbh);
	pcth = opcth;
}

sizew1(b: ref Box, cbw, cbh: int)
{
	st := b.st;
	w := specw(b, st.width, cbw);
	if(w < 0 && st.aspect > 0.0 && b.kind != Kreplaced && (sh := spech(b, st.height, cbh)) >= 0) {
		w = transferred(b, clamph(b, sh, cbh));	# the height as used, within its min and max
		if(w >= 0 && zlen(st.width) && st.width.kind == Style->Lauto)
			w = zapply(b, st.width, w);	# calc-size(auto, ...) of that (calc-size-aspect-ratio-001)
	}
	if(w < 0) {
		if(b.kind == Kreplaced) {
			(iw, nil) := replacedsize(b, cbw, cbh);	# a percentage height transfers to the width
			w = iw + hextra(b);
		} else if(b.kind == Ktable && st.width.kind == Style->Lauto) {
			(mn, mx) := intrinsic(b);
			if((tx := tablepctmax(b) + mgs(b)) > mx)
				mx = tx;	# its percentage columns widen it (table-cell-width-0-excess-width-distribution)
			g := mgs(b);	# (the intrinsic sizes are margin boxes: border-spacing-095's negative margins)
			w = fit(mn - g, mx - g, cbw - b.ml - b.mr);
		} else {
			# auto: fill, but if min/max-width step in, auto
			# margins take up the difference
			w = cbw - b.ml - b.mr;
			cw := clampw(b, transferw(b, w, cbh), cbw);
			b.w = cw;
			if(cw == w)
				return;
			w = cw;
		}
	}
	if(st.width.kind != Style->Lpx && st.width.kind != Style->Lcalc)
		w = transferw(b, w, cbh);	# a keyword width is bounded through the ratio like an auto one
	w = clampw(b, w, cbw);
	b.w = w;
	automargins(b, cbw);
}

# auto margins share what is left over of the width cbw (§10.3.3); the
# margins hold their non-auto values (an auto one 0) on entry
automargins(b: ref Box, cbw: int)
{
	st := b.st;
	w := b.w;
	free := cbw - w - b.ml - b.mr;
	lauto := st.ml.kind == Style->Lauto;
	rauto := st.mr.kind == Style->Lauto;
	if(lauto && rauto) {
		b.ml = free/2;
		if(b.ml < 0)
			b.ml = 0;
		b.mr = cbw - w - b.ml;
	} else if(lauto && (free >= 0 || b.parent != nil && b.parent.st.dirrtl))
		b.ml += free;
	else if(lauto)
		b.mr += free;	# over-constrained: the auto margin is zero, and margin-right gives (§10.3.3; block-non-replaced-width-002)
	else if(rauto)
		b.mr += free;
	else if(free > 0 && (ka := kidalign(b)) != 0) {
		# <center> and align= place their block children too (HTML
		# §15.3.3: text-align: -webkit-center and kin), as pages of
		# their era expect: plan9.io's tables, centred in a <td
		# align=center>, were at its left
		case ka {
		Style->Acenter =>
			b.ml += free/2;
			b.mr += free - free/2;
		Style->Aright =>
			b.ml += free;
		* =>
			b.mr += free;
		}
	} else if(free != 0 && b.parent != nil && b.parent.st.dirrtl)
		b.ml += free;	# over-constrained in a right-to-left block: margin-left gives (§10.3.3)
}

# where the box's container places its block children, by its
# text-align (through its anonymous blocks, which have its style)
kidalign(b: ref Box): int
{
	for(p := b.parent; p != nil; p = p.parent) {
		if(p.node != 0 || p.kind != Kblock)
			return p.st.kidalign;
	}
	return 0;
}

# Lay out a block-level box whose width is settled; set its height and
# its children's geometry.  fc is the block formatting context its
# content takes part in and (ox, oy) where its border box sits in it.
# Returns its top and bottom margins, collapsed with any of its
# children's that adjoin them, and whether its own margins collapse
# through it.
# ---- laying a box out again the same way ----
#
# A flex container lays each item out several times (for its content
# height, at its final size, with that height imposed), and each of
# those lays out the item's children; nested, the work multiplied with
# depth: GitHub's repository page laid out 1,916 boxes 198,703 times.
# A box laid out again in the same layout with the same inputs as its
# last time is as that left it, unless something has moved its content
# since (shiftcontent, shiftx forget the record): its height, which
# callers set after, is put back, the absolutely positioned boxes it
# left for containing blocks outside it are left again, and the result
# is the same.  Only a box laid out in a formatting context of its own
# (no floats around it to read or add to) is recorded, and not a
# subgrid: its tracks are its parent's, handed to it (subcw, subrh)
# before each layout and different from one to the next.

Memo: adt {
	box:	ref Box;
	gen:	int;
	w, cbw, cbh, ox, oy, flags, imph, pcth:	int;
	h:	int;
	r1, r2:	Margin;
	r3:	int;
	tf, ef:	real;	# the fraction its top was below its y, and its bottom below y+h (topfrac, endfrac)
	abs:	list of ref Abs;	# the absolutely positioned boxes it left pending
	hgen:	int;		# the layout hc is from
	hc:	list of ref Hmemo;	# heights it came out at, newest first, for measuring
};
memos: array of ref Memo;

# Measuring: laying a box out only for the height it comes out at, its
# insides to be laid out again before anything reads them (a flex item
# measured before it is stretched; a column item's content height).  A
# box measured before at the same constraints gives its height from
# Memo.hc without being laid out, and imposeh gives a box its height
# without laying it out again, since only the height is read.  A box
# laid out while measuring may so hold boxes laid out for other
# constraints, so its Memo does not stand for it.  What reads the
# insides of what it lays out (an atomic inline's baseline, a table
# cell's) is never measuring.  Each nesting of flex containers laid
# out each item twice, and those inside it twice for each of those
# (github.com: 85,000 block layouts for 2,900 nodes).
measuring := 0;
Hmemo: adt {
	w, cbw, cbh, ox, oy, flags, imph, pcth:	int;
	h:	int;
	r1, r2:	Margin;
	r3:	int;
	tf, ef:	real;
};

# Fractions of a pixel between blocks, as Chromium keeps them (to 1/64
# px) and rounds only to paint: a box's true top is topfrac below the y
# it is given (its caller sets it just before layblock, which takes it),
# and layblock leaves in endfrac how far its true bottom is below y+h.
# A box whose height is its content's continues its lines or children
# from the fraction; one whose height is given passes it through.  Each
# box is then as tall as the difference of its rounded true edges: three
# paragraphs of 69.6px are 209px, not 210 (Rust's book), and nothing
# between two boxes is left a pixel apart or overlapping.
topfrac := 0.0;
endfrac := 0.0;
inlinestart := 0.0;	# where layinline's first line's true top is below its y
inlineend := 0.0;	# where its last line's true bottom is below its height
Nhmemo: con 4;
nmemo := 0;
abseq := 0;	# Abs records made, for knowing those a layout leaves

memokey(b: ref Box): (int, int)
{
	flags := 0;
	imph := 0;
	if(asauto == b)
		flags |= 1;
	if(imposed == b) {
		flags |= 2;
		imph = imposedh;
	}
	if(nowidth == b)
		flags |= 4;
	return (flags, imph);
}

memoof(b: ref Box): ref Memo
{
	if(b.memo > 0 && b.memo < nmemo && memos[b.memo].box == b)
		return memos[b.memo];
	return nil;
}

forget(b: ref Box)
{
	if((m := memoof(b)) != nil)
		m.gen = -1;
}

layblock(l: ref L, b: ref Box, cbw, cbh: int, fc: ref Fctx, ox, oy: int): (Margin, Margin, int)
{
	if(b != fsbusy && b.kind == Kblock && istag(b, Dom->Tfieldset) && (li := legendof(b)) >= 0)
		return layfieldset(l, b, li, cbw, cbh, fc, ox, oy);
	if(fc != nil || pcthbox != nil || b.subcw != nil || b.subrh != nil)
		return layblock1(l, b, cbw, cbh, fc, ox, oy);
	tf := topfrac;
	(flags, imph) := memokey(b);
	if((m := memoof(b)) != nil && m.gen == laygen && m.w == b.w && m.cbw == cbw && m.cbh == cbh &&
	   m.ox == ox && m.oy == oy && m.flags == flags && m.imph == imph && m.pcth == pcth && m.tf == tf) {
		topfrac = 0.0;
		quirktop = quirkbot = 0;
		endfrac = m.ef;
		b.h = m.h;
		b.hf = m.ef - tf;
		for(a := m.abs; a != nil; a = tl a) {
			x := ref *hd a;
			if(x.icb != nil || x.flexsp >= 1 && x.flexsp <= 3)
				x.area = nil;	# found from the containing block when it is laid out
			pend(l, x);
		}
		return (m.r1, m.r2, m.r3);
	}
	if(measuring && m != nil && m.hgen == laygen)
		for(hl := m.hc; hl != nil; hl = tl hl) {
			e := hd hl;
			if(e.w == b.w && e.cbw == cbw && e.cbh == cbh && e.ox == ox && e.oy == oy &&
			   e.flags == flags && e.imph == imph && e.pcth == pcth && e.tf == tf) {
				topfrac = 0.0;
				endfrac = e.ef;
				b.h = e.h;
				b.hf = e.ef - tf;
				return (e.r1, e.r2, e.r3);
			}
		}
	seq0 := abseq;
	(r1, r2, r3) := layblock1(l, b, cbw, cbh, fc, ox, oy);
	abs: list of ref Abs;
	for(p := l.pending; p != nil; p = tl p)
		if((hd p).seq > seq0)
			abs = ref *hd p :: abs;
	if(m == nil) {
		if(memos == nil || nmemo >= len memos) {
			na := array[2 * nmemo + 1024] of ref Memo;
			if(memos != nil)
				na[0:] = memos[0:nmemo];
			memos = na;
		}
		if(nmemo == 0)
			nmemo = 1;
		m = ref Memo;
		m.box = b;
		b.memo = nmemo;
		memos[nmemo++] = m;
	}
	(m.gen, m.w, m.cbw, m.cbh, m.ox, m.oy, m.flags, m.imph, m.pcth) = (laygen, b.w, cbw, cbh, ox, oy, flags, imph, pcth);
	m.h = b.h;
	(m.r1, m.r2, m.r3) = (r1, r2, r3);
	(m.tf, m.ef) = (tf, endfrac);
	m.abs = abs;
	if(measuring)
		m.gen = -1;
	# the height, for measuring
	if(m.hgen != laygen) {
		m.hgen = laygen;
		m.hc = nil;
	}
	e := ref Hmemo(b.w, cbw, cbh, ox, oy, flags, imph, pcth, b.h, r1, r2, r3, tf, endfrac);
	nl: list of ref Hmemo;
	n := 1;
	for(ol := m.hc; ol != nil && n < Nhmemo; ol = tl ol) {
		x := hd ol;
		if(x.w != e.w || x.cbw != cbw || x.cbh != cbh || x.ox != ox || x.oy != oy ||
		   x.flags != flags || x.imph != imph || x.pcth != pcth) {
			nl = x :: nl;
			n++;
		}
	}
	rest: list of ref Hmemo;
	for(; nl != nil; nl = tl nl)
		rest = hd nl :: rest;
	m.hc = e :: rest;
	return (r1, r2, r3);
}

layblock1(l: ref L, b: ref Box, cbw, cbh: int, fc: ref Fctx, ox, oy: int): (Margin, Margin, int)
{
	if(b.kind == Kblock && b != mcbusy && ismc(b)) {
		(n, w, g) := mccols(b, b.w - hextra(b));
		if(n > 1 || n == 1 && specheight(b, cbh) >= 0) {	# one column of a fixed height: what does not fit, in columns beyond it (column-scroll-marker-013)
			# laid out as one column as wide as a column, then cut
			full := b.w;
			ob := mcbusy;
			mcbusy = b;
			b.w = w + hextra(b);
			(r1, r2, r3) := layblock1(l, b, cbw, cbh, fc, ox, oy);
			mcbusy = ob;
			b.w = full;
			mcbalance(b, n, w, g, cbh);
			return (r1, r2, r3);
		}
		mcdrop(b);
	}
	qt := quirktop;	# this box's own top margin is dropped by the quirk: so may its first child's
	qb := quirkbot;
	quirktop = quirkbot = 0;
	tf := topfrac;
	topfrac = 0.0;
	endfrac = tf;	# a box whose height is not its content's passes the fraction through
	b.hf = 0.0;
	case b.kind {
	Kreplaced =>
		h := specheight(b, cbh);
		hf := 0.0;
		if(h >= 0 && b.st.height.kind == Style->Lpx && b.st.height.pct == 0.0 && b.st.display == Style->Dblock)
			hf = b.st.height.px - real ir(b.st.height.px);	# a height of 12.5px: the half carried on (image-fractional-height-with-wide-aspect-ratio)
		if(h < 0 && b.orth != nil && b.st.aspect > 0.0 && b.w > 0) {
			h = ratioh(b, b.w);	# an orthogonal box's height through its ratio
			# no less than its content, unless a min-height or a scroller says otherwise
			if(b.st.minheight.kind == Style->Lauto && !isscroller(b)) {
				ch := replacedheight(b, cbw, cbh) + vextra(b);
				if(ch > h)
					h = ch;
			}
		}
		if(h < 0) {
			h = replacedheight(b, cbw, cbh) + vextra(b);
			hf = replfrac;
		}
		if(kwsize(b.st.minheight) || kwsize(b.st.maxheight)) {
			# a keyword min or max height: the height the used width
			# gives through the ratio (replaced-min-height-min-content)
			cw := b.w - hextra(b);
			(niw, nih) := natsize(b);
			ratio := aspect(b, niw, nih);
			if(ratio > 0.0 && cw > 0) {
				kh := ir(real cw / ratio) + vextra(b);
				if(kwsize(b.st.maxheight) && h > kh)
					h = kh;
				if(kwsize(b.st.minheight) && h < kh)
					h = kh;
			}
		}
		b.h = clamph(b, h, cbh);
		if(b.h == h)
			b.hf = hf;	# an image scaled to its width: its height in fractions, as Chromium's
		if(b.hf != 0.0 && (sh := ir(tf + real b.h + b.hf)) != b.h && sh > 0) {
			# its edges snapped where they fall, the fraction kept:
			# 12.5px images from 62.5 are 12 high (image-fractional-height-with-wide-aspect-ratio)
			b.hf += real (b.h - sh);
			b.h = sh;
		}
		endfrac = tf + b.hf;
		return (mtop(b, cbw), mbot(b, cbw), 0);
	Kflex =>
		layflex(l, b, cbw, cbh);
		positioned(l, b);
		endfrac = tf;	# (its items laid out since set it)
		return (mtop(b, cbw), mbot(b, cbw), 0);
	Kgrid =>
		laygrid(l, b, cbw, cbh);
		positioned(l, b);
		endfrac = tf;	# (its items laid out since set it)
		return (mtop(b, cbw), mbot(b, cbw), 0);
	Ktable =>
		laytable(l, b, cbw, cbh);
		# a positioned row group or row holds what is absolutely
		# positioned in its cells (position-relative-table-tbody-*)
		for(i := 0; i < len b.kids; i++) {
			g := b.kids[i];
			for(j := 0; j < len g.kids; j++)
				positioned(l, g.kids[j]);
			positioned(l, g);
		}
		positioned(l, b);
		endfrac = tf;	# (its items laid out since set it)
		return (mtop(b, cbw), mbot(b, cbw), 0);
	}
	cw := b.w - hextra(b);
	if(cw < 0)
		cw = 0;
	sh := specheight(b, cbh);
	ch := -1;		# content height for percentages inside
	if(sh >= 0)
		ch = clamph(b, sh, cbh) - vextra(b);	# its height as used, within min-height and max-height (max-height-applies-to-017)
	else if((rh := ratioh(b, b.w)) >= 0 && b.st.minheight.kind == Style->Lauto)
		ch = rh - vextra(b);	# from its width through its ratio: definite (Sizing 4 §5.3)
	else if(quirkpass(b) || b.node == 0 && b.kind == Kblock && b.parent != nil && (b.parent.kind == Kblock || b.parent.kind == Kcell))
		ch = cbh;	# the percentage height calculation quirk: through auto-height blocks to the nearest definite one, but not a cell's child; an anonymous block is passed through (CSS 2.2 §9.2.1.1)
	bfc := isbfc(b) || b == l.root || fc == nil;	# the root holds the initial formatting context
	if(bfc) {
		fc = ref Fctx(nil, nil, nil, nil);
		ox = oy = 0;
	}
	cx := ox + b.bl + b.pl;	# content box, in fc
	cy := oy + b.bt + b.pt;
	passtop := !bfc && b.bt == 0 && b.pt == 0 && nopad(b.st.pt);
	passbot := !bfc && b.bb == 0 && b.pb == 0 && nopad(b.st.pb) && sh < 0;
	passempty := !bfc && b.bb == 0 && b.pb == 0 && nopad(b.st.pb) && sh <= 0;	# margins may collapse through it if nothing is in it: a height of zero or auto (§8.3.1)
	mnh := b.st.minheight;
	mhhold := passbot && !(mnh.kind == Style->Lauto || mnh.kind == Style->Lpx && mnh.px == 0.0 && mnh.pct == 0.0);
	if(mhhold)
		passbot = 0;	# a min-height stops the last child's margin collapsing through (§8.3.1)
	if(passbot && istag(b, Dom->Tdetails) && !curdoc.hasattr(b.node, "open"))
		passbot = 0;	# a closed details' content is a hidden box after its summary, contained (HTML §15.3.12): the summary's margin stays inside
	top := mtop(b, cbw);
	bot := mbot(b, cbw);
	contenth := 0;
	empty := 0;
	ef := tf;	# where the content's true bottom is below its rounded height
	if(haslines(b)) {
		inlinestart = tf;
		(sacb, sach) := (autoclampbox, autoclamph);
		if(b.st.clamp < 0 || b.st.clamp > 0 && b.st.wbox & Style->WBclampht)
			(autoclampbox, autoclamph) = (b, autoclampavail(b, sh, cbh));
		contenth = layinline(l, b, cw, ch, fc, ox, oy);
		(autoclampbox, autoclamph) = (sacb, sach);
		inlinestart = 0.0;
		ef = inlineend;
		if(len b.lines > 0)
			passtop = passbot = 0;
		else {
			# only collapsible white space: no line boxes, so its
			# margins may collapse through it (§8.3.1)
			mh := b.st.minheight;
			if(passtop && passempty && b.kind == Kblock &&
			   (mh.kind == Style->Lauto || mh.kind == Style->Lpx && mh.px == 0.0 && mh.pct == 0.0))
				empty = 1;
		}
	} else {
		(sanb, sana) := (autonest, autonestavail);
		if(clampof(b) < 0)
			(autonest, autonestavail) = (b, autoclampavail(b, sh, cbh));
		pending := Margin(0, 0, 0.0, 0.0);
		pendingclear := 0;	# the pending margins are an empty cleared box's: they end in this box (§8.3.1)
		cury := 0;
		cfrac := tf;	# how far below cury the content's true bottom so far is
		adjoining := passtop;	# still at the top, margins adjoin ours
		adjfloat := 0;	# a float placed here while they did: it moves with this box
		# margin-trim: the first in-flow child's start margin and the
		# last's end margin, what collapses with them included, are
		# trimmed away (Box 4 §4)
		firstflow := 1;
		lastflow := -1;
		# quirks mode: the UA's margins of the first and last in-flow
		# children of a body or a cell, and of what collapses with them,
		# are dropped (HTML §15.3.3; Quirks §3.2)
		qcont := quirkcontainer(b);
		# (only inside it: a margin that collapses through the body's
		# edge is the body's, and kept, as Blink keeps it)
		qfirst := qcont && !passtop || qt && passtop;
		qlast := -1;
		qend := qcont && !passbot || qb && passbot;
		if(b.st.margintrim & 2 || qend)
			for(j := 0; j < len b.kids; j++)
				if(!isabs(b.kids[j]) && !isfloat(b.kids[j]))
					qlast = j;
		if(b.st.margintrim & 2)
			lastflow = qlast;
		if(!qend)
			qlast = -1;
		for(j = qlast + 1; qlast >= 0 && j < len b.kids; j++)
			if(isfloat(b.kids[j]))
				qlast = -1;	# Blink drops it only at the container's end, after a float that follows is placed below it
		emptyk: array of int;	# which kids margins collapsed through, for block-end trimming
		if(b.st.margintrim & 2)
			emptyk = array[len b.kids] of {* => 0};
		for(i := 0; i < len b.kids; i++) {
			k := b.kids[i];
			if(isabs(k)) {
				sx := staticx(b);
				if(k.st.wasinline && fc != nil) {
					# an inline-level box's static position: on a line
					# of its own here, aligned as text would be (Position 3 §3.1)
					sy := cy + cury + msum(pending);
					(lx, rx) := band(fc, sy, sy + 1, cx, cx + cw);
					sx = b.bl + b.pl + lx - cx;
					al := b.st.align;
					if(b.st.dirrtl && al == Style->Astart || !b.st.dirrtl && al == Style->Aend)
						al = Style->Aright;
					case al {
					Style->Acenter =>	sx += (rx - lx)/2;
					Style->Aright =>	sx += rx - lx;
					}
					# on the first line: past its text-indent, at the
					# start (text-indent-with-absolute-pos-child)
					firstln := 1;
					for(j := 0; j < i; j++)
						if(!isoof(b.kids[j]))
							firstln = 0;
					if(firstln && !(b.st.indenteach & 2) && b.st.indent.kind != Style->Lauto && (al == Style->Aright) == b.st.dirrtl && al != Style->Acenter) {
						ind := res(b.st.indent, cw);
						if(b.st.dirrtl)
							sx -= ind;
						else
							sx += ind;
					}
				}
				pend(l, ref Abs(k, cbof(l, k), b, sx, b.bt + b.pt + cury + msum(pending), nil, b.st.dirrtl, nil, icbof(k), 0, 0, nil));
				continue;
			}
			if(isfloat(k)) {
				placefloat(l, k, fc, cx, cy + cury + msum(pending), cw, ch, ox, oy);
				if(adjoining)
					adjfloat = 1;
				continue;
			}
			edges(k, cw);
			trimtop := (b.st.margintrim & 1) && firstflow;
			trimbot := i == lastflow;
			qtop := qfirst && firstflow;
			qbot := i == qlast;
			firstflow = 0;
			if(trimtop || qtop && quirkymargin(k, 1))
				k.mt = 0;
			if(trimbot || qbot && quirkymargin(k, 2))
				k.mb = 0;
			sizew(k, cw, ch);
			# where it will go, before its own margins collapse
			ky := cury;
			if(!adjoining)
				ky += msum(collapse(pending, mval(k.mt)));
			cleared := 0;
			if(k.st.clear != Style->Cnone) {
				# the border edge goes no higher than the floats' bottom
				# margin edges (CSS 2.2 §9.5.2)
				cl := clearance(fc, k.st.clear) - cy;
				# its hypothetical position: a top margin collapsing
				# through this box still moves it down
				hyp := ky + msum(collapse(pending, topmargin(k, cw))) - msum(collapse(pending, mval(k.mt)));
				if(adjoining && adjfloat)
					hyp = ky;	# it and the floats beside it move down together (margin-collapse-142)
				else if(adjoining) {
					hyp = ky + msum(collapse(top, topmargin(k, cw))) - msum(top);
					# this box moves down by the margins collapsed
					# through its top so far, which clearance ends
					# (negative-clearance-after-bottom-margin)
					cl -= msum(top) - msum(mtop(b, cbw));
				}
				if(cl > hyp) {
					cleared = 1;
					# clearance: the margins above no longer collapse with
					# it, and its top border edge goes at the clearance,
					# its own margins (a child's collapsed through it
					# included) used up (margin-collapse-039)
					if(adjoining)
						adjoining = 0;
					cury = cl - msum(collapse(pending, topmargin(k, cw)));
					ky = cl;
				}
			}
			k.x = b.bl + b.pl + k.ml;
			if(isbfc(k) && fc.left != nil || isbfc(k) && fc.right != nil) {
				# a new formatting context does not overlap floats: it
				# narrows beside them, or, when it cannot get narrow
				# enough, moves down past them (CSS 2.2 §9.5); its whole
				# border box keeps clear when its height is known
				# (floats-wrap-top-below-bfc-001l)
				bh := 1;
				if((sh0 := spech(k, k.st.height, ch)) >= 0)
					bh = nz1(clamph(k, sh0, ch) + vextra(k));
				(lx, rx) := band(fc, cy + ky, cy + ky + bh, cx, cx + cw);
				if(lx > cx || rx < cx + cw) {
					# a box of auto width narrows to what is left (and may
					# overflow), but its margins must fit, and a table is
					# never narrower than its minimum; one with a width
					# moves down if its margin box does not fit.  Auto
					# margins take what is left beside the floats, not
					# of the whole width (floats-wrap-top-below-bfc-001r)
					if(k.st.ml.kind == Style->Lauto)
						k.ml = 0;
					if(k.st.mr.kind == Style->Lauto)
						k.mr = 0;
					# of auto width: its margins at least (floats-wrap-bfc-with-margin-005),
					# and as much room as negative ones would widen it by,
					# as Blink measures it (floats-wrap-bfc-with-margin-001)
					autow := (k.st.width.kind == Style->Lauto || stretchkw(k.st.width)) && k.kind != Ktable;
					(eml, emr) := sidem(k, autow, lx, rx, cx, cw, b.st.dirrtl);
					need := sideneed(k, eml, emr);
					# a min-width or max-width of stretch is the room's
					# (stretch/bfc-next-to-float-2)
					smin := stretchkw(k.st.minwidth);
					smax := k.st.maxwidth.kind != Style->Lnone && stretchkw(k.st.maxwidth);
					if(k.st.width.kind != Style->Lauto && !stretchkw(k.st.width)) {
						need = k.ml + k.w;
						if(smax)
							need = eml + emr + hextra(k);
						else if(smin && (sw := specw(k, k.st.width, cw)) >= 0)
							need = k.ml + max(sw, hextra(k));
					} else if(k.kind == Ktable) {
						(tmn, nil) := contribution(k);
						need = tmn - k.mr;
					}
					# of auto size with a ratio, its height is its width's:
					# it goes where that whole box fits beside the floats
					# (aspect-ratio/floats-aspect-ratio-001)
					ratio := sh0 < 0 && k.st.height.kind == Style->Lauto && k.st.aspect > 0.0 && !truereplaced(k) &&
						(k.st.width.kind == Style->Lauto || stretchkw(k.st.width));
					# one of a fixed width with fixed margins: the floats
					# take up its margins where they reach into them, and
					# its border box goes where its margin would put it,
					# or past the float (float-avoids-float-with-margin-012)
					absorb := k.st.width.kind != Style->Lauto && !stretchkw(k.st.width) && k.kind != Ktable && !smin && !smax &&
						k.st.ml.kind != Style->Lauto && k.st.mr.kind != Style->Lauto && k.ml >= 0 && k.mr >= 0;
					for(tries := 0; tries < 1000 && (lx > cx || rx < cx + cw); tries++) {
						if(absorb && absorbfits(k, lx, rx, cx, cw, b.st.dirrtl) ||
						   !absorb && rx - lx >= need) {
							if(!ratio && sh0 < 0) {
								# of auto height: as tall as it comes out at
								# that width, which must not reach a float
								# further down (floats-bfc-003,
								# table-among-floats-001)
								# where it is too tall for the room, the room
								# the whole of it leaves at the same place,
								# narrower, is tried before going further down
								# (floats-bfc-003)
								fits := 0;
								for(tw := 0; tw < 20; tw++) {
									w0 := k.w;
									if(k.w > rx - lx - eml - emr && (k.st.width.kind == Style->Lauto || stretchkw(k.st.width)))
										k.w = clampw(k, rx - lx - eml - emr, cw);
									layblock(l, k, cw, ch, nil, 0, 0);
									th := k.h;
									k.w = w0;
									(l2, r2) := band(fc, cy + ky, cy + ky + nz1(th), cx, cx + cw);
									if(l2 == lx && r2 == rx) {
										fits = 1;
										break;
									}
									(lx, rx) = (l2, r2);
									if(autow) {	# (a table's need, or a box's of a width, stays: floats-wrap-bfc-006)
										(eml, emr) = sidem(k, autow, lx, rx, cx, cw, b.st.dirrtl);
										need = sideneed(k, eml, emr);
									}
									if(rx - lx < need)
										break;
								}
								if(fits)
									break;
							} else if(!ratio)
								break;
							else {
								rw := rx - lx - k.ml - k.mr;
								if(rw > k.w)
									rw = k.w;
								rh := ratioh(k, clampw(k, rw, cw));
								if(rh < 0)
									break;
								(l2, r2) := band(fc, cy + ky, cy + ky + nz1(clamph(k, rh, ch)), cx, cx + cw);
								if(l2 == lx && r2 == rx)
									break;
							}
						}
						n := nextfloat(fc, cy + ky);
						if(n < 0)
							break;
						ky = n - cy;
						cury = ky - msum(collapse(pending, mval(k.mt)));
						cleared = 1;
						adjoining = 0;
						(lx, rx) = band(fc, cy + ky, cy + ky + bh, cx, cx + cw);
						if(autow) {	# (a table's need, or a box's of a width, stays: floats-wrap-bfc-006)
							(eml, emr) = sidem(k, autow, lx, rx, cx, cw, b.st.dirrtl);
							need = sideneed(k, eml, emr);
						}
					}
					# where it fits, a negative margin on a side a float
					# is beside, even one of no width, does not take it
					# over the float (zero-width-floats-positioning)
					if(autow && eml < 0 && floatat(fc, 1, cy + ky, cy + ky + bh, lx))
						eml = 0;
					if(autow && emr < 0 && floatat(fc, 0, cy + ky, cy + ky + bh, rx))
						emr = 0;
					avail := rx - lx - eml - emr;
					if(autow && (lx > cx || rx < cx + cw) && eml + emr < 0) {
						# beside a float, negative margins only hold its
						# border box at least as wide as they take back
						# (CSS 2.2 §10.3.3), never wider than the room
						# (floats-wrap-bfc-with-margin-002, -003)
						avail = max(rx - lx - max(eml, 0) - max(emr, 0), -(eml + emr));
						(eml, emr) = (max(eml, 0), max(emr, 0));	# (and placed at the room's edge)
					}
					if(k.w > avail && (k.st.width.kind == Style->Lauto || stretchkw(k.st.width)))
						k.w = clampw(k, avail, cw);
					if(smin || smax) {
						sw := specw(k, k.st.width, cw);
						if(sw < 0)
							sw = k.w;
						if(!smax && k.st.maxwidth.kind != Style->Lnone && (mx := specw(k, k.st.maxwidth, cw)) >= 0 && sw > mx)
							sw = mx;
						if(!smin && (mn := specw(k, k.st.minwidth, cw)) >= 0 && sw < mn)
							sw = mn;
						if(smax && sw > avail)
							sw = avail;
						if(smin && sw < avail)
							sw = avail;
						k.w = max(sw, hextra(k));
					}
					automargins(k, rx - lx);
					k.x = lx - ox + k.ml;
					if(autow && eml != k.ml)
						k.x = lx - ox + eml;
					if(absorb && absorbfits(k, lx, rx, cx, cw, b.st.dirrtl)) {
						if(b.st.dirrtl)
							k.x = min(rx, cx + cw - k.mr) - k.w - ox;
						else
							k.x = max(lx, cx + k.ml) - ox;
					}
				}
			}
			if(cleared)
				cfrac = 0.0;	# at the clearance, a whole pixel
			# the fraction the margins above it were rounded by moves
			# its true top too: 18.72px margins about a 22px heading
			# put the text after it at 85.44, not 86 (a whole pixel
			# when the fractions pass a half)
			mshift := 0;
			topfrac = cfrac;
			if(!adjoining && !cleared) {
				t := cfrac + msumf(collapse(pending, mtop(k, cw)));
				mshift = ir(t);
				topfrac = t - real mshift;
			}
			if(dbgline) sys->fprint(sys->fildes(2), "KID node=%d adj=%d cl=%d cfrac=%g pend=%d/%g mt=%d/%g topfrac=%g\n", k.node, adjoining, cleared, cfrac, msum(pending), msumf(pending), k.mt, mfrac(k.st.mt, k.mt, cw), topfrac);
			quirktop = qtop;
			quirkbot = qbot;
			nfl0 := len fc.left + len fc.right;
			(kt, kb, kempty) := layblock(l, k, cw, ch, fc, ox + k.x, oy + b.bt + b.pt + ky);
			if(adjoining && kempty && len fc.left + len fc.right > nfl0)
				adjfloat = 1;	# floats in an empty box at the top move with this one too (adjoining-float-before-clearance)
			topfrac = 0.0;
			kef := endfrac;
			if(trimtop) {
				kt = Margin(0, 0, 0.0, 0.0);
				if(kempty) {
					kb = Margin(0, 0, 0.0, 0.0);	# one collapsed set at the container's start
					firstflow = 1;	# and the next box's top margin collapses with it: trimmed too (block-container-block-in-inline-*)
				}
			}
			if(trimbot) {
				kb = Margin(0, 0, 0.0, 0.0);
				if(kempty)
					kt = Margin(0, 0, 0.0, 0.0);
			}
			if(kempty) {
				if(emptyk != nil)
					emptyk[i] = 1;
				# margins collapse through an empty box
				m := collapse(kt, kb);
				# where its top border edge would be with a bottom border
				# (§8.3.1): after the margins above, its own top included
				if(adjoining) {
					top = collapse(top, m);
					k.y = b.bt + b.pt + cury;
				} else if(cleared) {
					# the clearance has taken the place of its margins
					k.y = b.bt + b.pt + ky;
					# its collapsed margins begin where its top margin
					# does, above the clearance; a following margin joins
					# them rather than adding (margin-collapse-clear-012)
					cury = k.y - b.bt - b.pt - msum(kt);
					pending = m;
					pendingclear = 1;
				} else {
					k.y = b.bt + b.pt + cury + msum(collapse(pending, kt));
					pending = collapse(pending, m);
				}
				relative(k, cw, ch);
				continue;
			}
			if(adjoining) {
				top = collapse(top, kt);
				k.y = b.bt + b.pt + cury;
				adjoining = 0;
			} else {
				m := collapse(pending, kt);
				k.y = b.bt + b.pt + cury + msum(m) + mshift;
			}
			if(cleared)
				k.y = b.bt + b.pt + ky;	# at the clearance, whatever its margins collapsed to (nested-clearance-new-formatting-context)
			cury = k.y - b.bt - b.pt + k.h;
			cfrac = kef;
			pending = kb;
			pendingclear = 0;
			relative(k, cw, ch);
		}
		if(b.st.margintrim & 2) {
			pending = Margin(0, 0, 0.0, 0.0);	# the collapsed set at the end, trimmed whole
			# and the empty boxes in it sit where the content ends, their
			# margins gone (block-container-block-end-self-collapsing-and-border)
			for(j = len b.kids - 1; j >= 0 && !adjoining; j--) {
				k := b.kids[j];
				if(isabs(k) || isfloat(k))
					continue;
				if(!emptyk[j] || k.st.position == Style->Prelative)
					break;
				k.y = b.bt + b.pt + cury;
			}
		}
		if(adjoining) {
			# no in-flow content at all
			mh := b.st.minheight;
			if(passempty && (mh.kind == Style->Lauto || mh.kind == Style->Lpx && mh.px == 0.0 && mh.pct == 0.0) &&
			   b.kind == Kblock) {
				empty = 1;
				top = collapse(top, pending);
			}
		} else if(passbot && !pendingclear && !maxcuts(b, cury, cbh))
			bot = collapse(bot, pending);
		else if(mhhold && !pendingclear) {
			# a min-height that raises the box above its content holds
			# the last child's margin: it neither escapes nor adds to the
			# content, as browsers have it (margin-collapse-min-height-001);
			# one that does not lets it collapse through as usual (-003)
			mn := spech(b, b.st.minheight, cbh);
			if(mn >= 0 && cury >= mn - vextra(b))
				bot = collapse(bot, pending);
		} else {
			t := cfrac + msumf(pending);
			cury += msum(pending) + ir(t);
			cfrac = t - real ir(t);
		}
		contenth = cury;
		ef = cfrac;
		(autonest, autonestavail) = (sanb, sana);
	}
	if(bfc && clampof(b) == 0) {
		# a formatting context's height takes in its floats, but
		# not a line-clamp container's (line-clamp-with-floats-015, -016)
		fb := floatbottom(fc) - b.bt - b.pt;
		if(fb > contenth) {
			contenth = fb;
			ef = tf;
		}
		if(contenth > 0)
			empty = 0;
	}
	if((ncl := clampof(b)) < 0 && len b.lines == 0) {
		# line-clamp: auto, as many lines as fit
		ncl = 0;
		clampblocks = 1;
		if((avail := autoclampavail(b, sh, cbh)) >= 0) {
			ncl = clampfit(b, b.bt + b.pt + avail, 0, 0);
			if(ncl == 0 && contenth > avail) {
				# not a line fits: the clamp point is after the last
				# block that ends within it, lines or none
				# (line-clamp-auto-069)
				last := 0;
				for(j := 0; j < len b.kids; j++) {
					c := b.kids[j];
					if(isabs(c) || isfloat(c))
						continue;
					if(c.y + c.h - b.bt - b.pt > avail) {
						for(k := j; k < len b.kids; k++)
							if(!isabs(b.kids[k]) && !isfloat(b.kids[k]))
								clamphide(b.kids[k]);
						contenth = last;
						break;
					}
					last = c.y + c.h + c.mb - b.bt - b.pt;
				}
			}
		}
	}
	if(ncl > 0 && b.st.wbox & Style->WBclampht && len b.lines == 0
	&& (avail := autoclampavail(b, sh, cbh)) >= 0) {
		# line-clamp's count, and its height too (line-clamp-041)
		m := clampfit(b, b.bt + b.pt + avail, 0, 0);
		if(m > 0 && m < ncl)
			ncl = m;
	}
	if(ncl > 0 && len b.lines == 0 && (clampcount(b) > ncl || clampcount(b) == ncl && hasafter(b))) {
		# line-clamp over the lines of the blocks within it, in order
		(nil, cy, cm) := clampkids(b, ncl);
		if(cy >= 0)
			contenth = cy + cm - b.bt - b.pt;	# (a line-clamp container holds its content's margins)
	}
	clampblocks = 0;
	h := sh;
	if(b.kind == Kcell && h >= 0 && contenth + vextra(b) > h)
		h = contenth + vextra(b);	# a cell's height is its least (CSS 2 §17.5.3; content-081)
	if(h < 0) {
		h = contenth + vextra(b);
		if((c := containh(b)) >= 0) {
			h = c;
			if(h > 0)
				empty = 0;
		}
		(nil, rows) := textarea(b);
		if(rows > 0)
			h = ir(real rows * lineheight(b.st, face(b.st))) + vextra(b);	# rows lines, whatever it holds
		if((ah := ratioh(b, b.w)) >= 0) {
			# from its width; an auto min-height keeps the content in
			# (the automatic minimum, Sizing 4 §5.2.2)
			if(zlen(b.st.minheight) && b.st.minheight.kind == Style->Lauto && !isscroller(b)) {
				# min-height: calc-size(auto, ...): of the automatic minimum
				if((h = zapplyv(b, b.st.minheight, h)) < ah)
					h = ah;
			} else if(ah > h || b.st.minheight.kind != Style->Lauto || isscroller(b))
				h = ah;
			if(h > 0)
				empty = 0;
		}
		if(zlen(b.st.height) && b.st.height.kind == Style->Lauto && b != asauto) {
			h = zapplyv(b, b.st.height, h);	# calc-size(auto, ...) of its auto height (calc-size-aspect-ratio-002)
			if(h > 0)
				empty = 0;
		}
	}
	if(sh < 0 && (fill := quirkfill(l, b, cbh)) > h)
		h = fill;
	# min-content, max-content and fit-content block sizes are the
	# content's (Sizing 3 §3.1: for a block, its auto height), as a
	# min or a max beside another height (block-size-with-min-or-max-content-2)
	hauto := contenth + vextra(b);
	if((krh := ratioh(b, b.w)) >= 0)
		hauto = krh;	# with a ratio, the size its width gives (intrinsic-size-010)
	if(kwsize(b.st.maxheight) && h > hauto)
		h = hauto;
	b.h = clamph(b, h, cbh);
	if(kwsize(b.st.minheight) && b.h < hauto)
		b.h = hauto;
	if(empty && b.h != 0)
		empty = 0;
	# its height its content's: its bottom where the content's true one is
	if(sh < 0 && b.h == contenth + vextra(b) && ef > -0.5 && ef < 0.5)
		endfrac = ef;
	else if(sh >= 0 && b.h == sh && b.kind == Kblock && b.orth == nil && b != imposed
	&& (hf := spechfrac(b, cbh, sh)) != 0.0) {
		# a height of 62.5px: its edges snapped where they fall and the
		# fraction carried on, as a replaced box's (flexbox-basic-block-vert-001-ref)
		if((s2 := ir(tf + real b.h + hf)) != b.h && s2 > 0) {
			hf += real (b.h - s2);
			b.h = s2;
		}
		endfrac = tf + hf;
	} else
		endfrac = tf;
	b.hf = endfrac - tf;
	# align-content in a block container taller than its content
	# (Align 3 §5.1; outside-marker-with-align-content): a table
	# cell's is its vertical-align
	# a button's content is centred in it (HTML §15.5.4: its anonymous
	# button content box; containing-block-change-button-ref)
	ac := b.st.aligncontent;
	if(ac == Style->ALnormal && b.kind == Kblock && b.orth == nil && istag(b, Dom->Tbutton))
		ac = Style->ALcenter;
	if(b.kind == Kblock && ac != Style->ALnormal && ac != Style->ALstart && ac != Style->ALstretch)
	if((free := b.h - vextra(b) - contenth) > 0) {
		dy := 0;
		case ac {
		Style->ALcenter or Style->ALaround or Style->ALevenly =>
			dy = free/2;
		Style->ALend or Style->ALflowend =>
			dy = free;
		}
		if(dy > 0)
			shiftcontent(b, dy);
	}
	positioned(l, b);
	return (top, bot, empty);
}

# ---- flex layout (CSS Flexbox 1 §9) ----

Fi: adt {
	box:	ref Box;
	base:	real;		# flex base size (outer main margins excluded)
	hyp:	real;		# hypothetical main size: base clamped
	main:	real;		# target main size
	minm, maxm:	real;	# main-size clamps (maxm < 0: none)
	frozen:	int;
	mm:	int;		# main-axis margins
	cross:	int;		# outer cross size
	pos:	int;		# main position (margin edge)
};

Fline: adt {
	items:	array of ref Fi;
	cross:	int;
	pos:	int;
	base:	int;	# where its baseline-aligned items' baselines are, from its cross start
	below:	int;	# how far below it the lowest of them reaches
	lbelow:	int;	# its last-baseline items': how far below their baseline they reach
	labove:	int;	# and above it
};

# g is aligned by baselines with the others of its row: one row, and
# no auto margin across
gridbaseline(g: ref Gi, st: ref Style->St): int
{
	ks := g.box.st;
	as := ks.alignself;
	if(as == Style->ALauto)
		as = st.alignitems;
	if(g.empty || g.r1 <= g.r0 || ks.mt.kind == Style->Lauto || ks.mb.kind == Style->Lauto)
		return 0;
	# a height of its track's is cyclic with the track's baseline:
	# such an item does not take part (Align 3 §9.3)
	if(ks.height.pct != 0.0 || ks.minheight.pct != 0.0 || ks.maxheight.pct != 0.0)
		return 0;
	bk := 0;
	if(as == Style->ALbaseline)
		bk = 1;
	else if(as == Style->ALlastbaseline)
		bk = 2;
	if(bk != 0 && st.xposed && g.box.orth == nil && vert(ks.wmode) && lrmode(ks.wmode) != lrmode(st.wmode))
		bk = 3 - bk;	# its block flow the other way: its first baseline is on the grid's end side (Align 3 §9.1; grid-self-baseline-002)
	return bk;
}

# justify-self: baseline in a column (Align 3 9.3), as Chromium shares
# it: an item written vertical-lr, and a horizontal one by its border
# box's left edge, in the column's start group; one written vertical-rl
# in its end group, measured from the right.  Each is moved by what it
# lacks of its group's, which its column is given (horizontal grids
# laid out left to right only; grid-self-baseline-horiz-*)
colbaseside(g: ref Gi, st: ref Style->St): int
{
	k := g.box;
	ks := k.st;
	js := ks.justifyself;
	if(js == Style->ALauto)
		js = st.justifyitems;
	if(js != Style->ALbaseline || g.empty || g.c1 != g.c0 + 1 || ks.ml.kind == Style->Lauto || ks.mr.kind == Style->Lauto || issubgrid(k, 1))
		return 0;
	if(ks.width.pct != 0.0 || ks.minwidth.pct != 0.0 || ks.maxwidth.pct != 0.0)
		return 0;
	if(st.dirrtl && !st.xposed && k.orth == nil)
		return 0;	# (right to left: only a vertical item's groups are known; they are physical, grid-justify-baseline-001)
	if(k.orth == nil || st.xposed && !vert(k.orth.st.wmode))
		return 1;	# (a horizontal one in a vertical grid by its own baseline)
	if(st.xposed || !vert(k.orth.st.wmode))
		return 0;
	if(k.orth.st.wmode == Style->WMvlr || k.orth.st.wmode == Style->WMslr)
		return 1;
	return 2;
}

# its baseline from its margin box's left edge, or -1; w its border
# box's width, if not yet k.w.  In a vertical grid (laid out across),
# an item written as the grid is: its bottom edge, its under side
# (grid-self-baseline-vertical-rl-004)
colbaseoff(k: ref Box, xposed, w: int): int
{
	if(k.orth == nil && xposed)
		return k.ml + w;
	if(k.orth == nil)
		return k.ml;
	if(xposed) {
		(ok, by) := firstbaseline(k.orth);
		if(!ok)
			return -1;
		return k.ml + by;
	}
	in := k.orth;
	if(in.lines == nil || len in.lines == 0)
		return k.ml;	# (none: its line-under edge, the left; grid-self-baseline-changes-grid-area-size-009)
	ln := in.lines[0];
	if(in.st.wmode == Style->WMvlr || in.st.wmode == Style->WMslr)
		return k.ml + ln.base;	# (turned over, its baseline from the right where it was from the left: fragmetrics)
	return k.ml + in.h - ln.base;
}

# a subgrid's share of its parent's column baselines mx, own, over
# the columns c0..c1 it spans: from its own columns' edges
subbaselines(k: ref Box, c0, c1: int, mx, own: array of int): (array of int, array of int)
{
	if(mx == nil || c1 <= c0 || 2*c1 > len mx)
		return (nil, nil);
	n := c1 - c0;
	sb := array[2*n] of {* => -1};
	so := array[2*n] of {* => 0};
	for(j := 0; j < n; j++) {
		if((m := mx[2*(c0+j)]) >= 0) {
			if(j == 0)
				m -= k.ml + k.bl + k.pl;
			sb[2*j] = m;
		}
		if((m = mx[2*(c0+j)+1]) >= 0) {
			if(j == n-1)
				m -= k.mr + k.br + k.pr;
			sb[2*j+1] = m;
		}
		so[2*j] = own[2*(c0+j)];
		so[2*j+1] = own[2*(c0+j)+1];
	}
	return (sb, so);
}

# the last colbaseshims' groups: each column's start (2*c) and end
# (2*c+1) baseline, -1 none, and whether one has an item with a
# baseline of its own
cbmx, cbown: array of int;

# fmx, fown: baselines its groups share with others (a subgrid's
# parent's, or what sizing found, a subgrid's items among them)
colbaseshims(items: array of ref Gi, nc: int, st: ref Style->St, sizing: int, fmx, fown: array of int): (array of int, array of int)
{
	side := array[len items] of {* => 0};
	shim := array[len items] of {* => 0};
	cbmx = cbown = nil;
	off := array[len items] of int;
	mx := array[2*nc] of {* => -1};
	own := array[2*nc] of {* => 0};
	for(i := 0; i < len fmx && i < 2*nc; i++) {
		mx[i] = fmx[i];
		if(i < len fown)
			own[i] = fown[i];
	}
	for(i = 0; i < len items; i++) {
		g := items[i];
		if((s := colbaseside(g, st)) == 0 || g.c0 < 0 || g.c0 >= nc)
			continue;
		if(s == 2 && g.c1 - 1 != g.c0)
			continue;
		k := g.box;
		w := k.w;
		if(sizing) {
			(nil, mx) := contribution(k);	# (laid out as its column is sized)
			w = mx - k.ml - k.mr;
		}
		o := colbaseoff(k, st.xposed, w);
		if(o < 0)
			continue;
		if(s == 2)
			o = k.ml + k.orth.h + hextra(k) + k.mr - o + g.trail;
		else
			o += g.lead;	# (a subgrid's item: its edges between: column-grid-lanes-item-baseline-subgrid-001)
		side[i] = s;
		off[i] = o;
		r := 2*g.c0 + s - 1;
		if(o > mx[r])
			mx[r] = o;
		if(k.orth != nil || st.xposed)
			own[r] = 1;	# (in a vertical grid an item written as it is by its under side: grid-self-baseline-006)
	}
	for(i = 0; i < len items; i++)
		if(side[i] != 0) {
			r := 2*items[i].c0 + side[i] - 1;
			if(!own[r])
				side[i] = 0;	# none with a baseline of its own: each at its start, as Chromium has it (column-grid-lanes-item-baseline-003-ref)
			else
				shim[i] = mx[r] - off[i];
		}
	(cbmx, cbown) = (mx, own);
	return (side, shim);
}

# the items of each row that share its first or last baseline: where
# the row's baseline is from its start (rbase, 2*row) or end (2*row+1),
# how many share it, how tall a last-baseline group is above it; and
# each item is moved by what it lacks of its group's, which is added to
# what it asks of its row (Grid 2 §11.8; grid-self-baseline-changes-
# grid-area-size-*) until given back
baseshims(items: array of ref Gi, nr: int, st: ref Style->St): (array of int, array of int, array of int, array of int)
{
	rbase := array[2*nr] of int;
	nbase := array[2*nr] of int;
	rabove := array[nr] of int;
	shim := array[len items] of int;
	for(i := 0; i < len items; i++) {
		g := items[i];
		if((bk := gridbaseline(g, st)) == 0 || g.r0 < 0 || g.r0 >= nr)
			continue;
		ib := giedgebase(g, bk);
		r := gbrow(g, bk);
		if(nbase[r]++ == 0 || ib > rbase[r])
			rbase[r] = ib;
		if(bk == 2 && g.r1 == g.r0 + 1 && (a := g.box.h + g.box.mt + g.box.mb + g.lead - gitembase(g.box, bk)) > rabove[r/2])
			rabove[r/2] = a;
	}
	for(i = 0; i < len items; i++) {
		g := items[i];
		if((bk := gridbaseline(g, st)) != 0 && g.r0 >= 0 && g.r1 <= nr && nbase[r := gbrow(g, bk)] > 0) {
			shim[i] = rbase[r] - giedgebase(g, bk);
			g.extra += shim[i];
		}
	}
	return (rbase, nbase, rabove, shim);
}

# the baseline group an item aligned by baselines is in: its first
# row's start group, or its last row's end group (Align 3 §9.1: a
# spanning item shares its start-most or end-most track's;
# grid-self-alignment-baseline-with-grid-003)
gbrow(g: ref Gi, bk: int): int
{
	if(bk == 2)
		return 2*(g.r1 - 1) + 1;
	return 2*g.r0;
}

# an item's baseline from its area's start (1) or end (2) in its
# parent's row: past a subgrid's edges for a subgrid's item
giedgebase(g: ref Gi, bk: int): int
{
	if(bk == 1)
		return g.lead + itembase(g.box);
	return g.trail + itemlastbase(g.box);
}

# the shims a grid gave its subgrids' items aligned by baselines with
# its own, which the subgrids place them by
pshims: list of (ref Box, int, int);
pshimof(l: list of (ref Box, int, int), k: ref Box): (int, int)
{
	for(; l != nil; l = tl l) {
		(pk, bk, sh) := hd l;
		if(pk == k)
			return (bk, sh);
	}
	return (0, 0);
}

# an item in one lane of a row of lanes: whether it shares the lane's
# first (1) or last (2) baseline
lanebaseline(g: ref Gi, st: ref Style->St, down: int): int
{
	if(down)
		return 0;
	(a0, a1) := glines(g, down);
	if(a1 <= a0)
		return 0;
	return gridbaseline(ref Gi(g.box, 0, 1, 0, 1, 0, 0, 0, 0), st);
}

# an item's first (bk 1) or last (2) baseline from its margin box's
# top or bottom
gitembase(k: ref Box, bk: int): int
{
	if(bk == 1)
		return itembase(k);
	return itemlastbase(k);
}

# an item's last baseline from its margin box's bottom: its last line's,
# or, with none, its border box's bottom
itemlastbase(k: ref Box): int
{
	if(unturned(k)) {
		# its first baseline, from its bottom, where its block start is
		(ok, by) := firstbaseline(k);
		if(!ok)
			by = 0;
		return k.mb + by;
	}
	(ok, by) := lastbaseline(k);
	if(!ok)
		by = k.h;
	return k.h + k.mb - by;
}

# a vertical-rl box in a subtree turned over, which is not turned with
# it (xposekids): its block start is at the bottom of where it is laid
# out; its first and last baselines change sides (gridbaseline;
# grid-self-baseline-002)
unturned(k: ref Box): int
{
	return turning && k.orth == nil && k.st.xposed && vert(k.st.wmode) && !lrmode(k.st.wmode);
}

# the first item of a row flex container's first line aligned by
# baselines, if any: the first line ends where the items stop going on
# along it
flexbaseitem(b: ref Box): ref Box
{
	rev := b.st.flexdir == 1;
	if(b.st.dirrtl)
		rev = !rev;
	px := 0;
	first := 1;
	i0 := 0;	# where the line at the cross start begins
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isoof(k))
			continue;
		if(!first && (rev && k.x > px || !rev && k.x < px)) {
			if(b.st.flexwrap != 2)
				break;
			i0 = i;
			px = k.x;
			continue;
		}
		first = 0;
		px = k.x;
		if(i0 == 0 && selfalign(k, b) == Style->ALbaseline && k.st.mt.kind != Style->Lauto && k.st.mb.kind != Style->Lauto)
			return k;	# aligned by baselines in the first line (flexbox-baseline-multi-line-horiz-004)
	}
	if(i0 > 0)
		for(i = i0; i < len b.kids; i++)
			if(!isoof(b.kids[i]))
				return b.kids[i];	# wrap-reverse and none: the first of the line at the cross start (flexbox-baseline-multi-line-horiz-002)
	return nil;
}

# flex-wrap: balance: the items in as many lines as wrapping makes,
# the lines' lengths as alike as they can be: the sum of each line's
# squared difference from the room is least, no line longer than the
# room but one of a single item, and of equal sums the most items on
# the first line, then the second (Flexbox 2 §9.7); by their outer
# hypothetical main sizes. The lines are returned last first.
Maxbalanceitems: con 300;
flexbalance(fa: array of ref Fi, nl, gap, room: int): list of ref Fline
{
	n := len fa;
	sz := array[n + 1] of {* => 0.0};	# prefix sums of the sizes
	for(i := 0; i < n; i++) {
		h := fa[i].hyp + real fa[i].mm;
		if(h < 0.0)
			h = 0.0;
		sz[i+1] = sz[i] + h;
	}
	Inf: con 1e300;
	# cost of items i..j-1 as one line
	cost := array[n + 1] of array of real;
	for(i = 0; i < n; i++) {
		cost[i] = array[n + 1] of {* => Inf};
		for(j := i + 1; j <= n; j++) {
			ll := sz[j] - sz[i] + real (gap * (j - i - 1));
			if(ll > real room + 0.5 && j > i + 1)
				break;
			d := ll - real room;
			cost[i][j] = d * d;
		}
	}
	# best[l][i]: items i.. in l lines
	best := array[nl + 1] of array of real;
	for(l := 0; l <= nl; l++)
		best[l] = array[n + 1] of {* => Inf};
	best[0][n] = 0.0;
	for(l = 1; l <= nl; l++)
		for(i = n - 1; i >= 0; i--)
			for(j := i + 1; j <= n; j++) {
				if(cost[i][j] >= Inf)
					break;
				if(best[l-1][j] < Inf && (c := cost[i][j] + best[l-1][j]) < best[l][i])
					best[l][i] = c;
			}
	if(best[nl][0] >= Inf)
		return nil;
	# from the first line, the longest that still gives the least
	lines: list of ref Fline;
	i = 0;
	for(l = nl; l > 0; l--) {
		e := -1;
		for(j := n - l + 1; j > i; j--)
			if(cost[i][j] < Inf && best[l-1][j] < Inf &&
			   cost[i][j] + best[l-1][j] <= best[l][i] * (1.0 + 1e-9) + 1e-6) {
				e = j;
				break;
			}
		if(e < 0)
			return nil;
		lines = ref Fline(fa[i:e], 0, 0, 0, 0, 0, 0) :: lines;
		i = e;
	}
	return lines;
}

# sizes (last first) in nl contiguous lines at most, gap between: the
# least the longest line can be
narrowestlines(rl: list of int, gap, nl: int): int
{
	n := len rl;
	a := array[n] of int;
	for(i := n - 1; i >= 0; i--) {
		a[i] = hd rl;
		rl = tl rl;
	}
	if(nl > n)
		nl = n;
	if(n == 0)
		return 0;
	pre := array[n + 1] of {* => 0};
	for(i = 0; i < n; i++)
		pre[i+1] = pre[i] + a[i];
	# w[l][i]: items i.. in l lines
	Big: con 16r3fffffff;
	w := array[nl + 1] of array of int;
	for(l := 0; l <= nl; l++)
		w[l] = array[n + 1] of {* => Big};
	w[0][n] = 0;
	for(l = 1; l <= nl; l++)
		for(i = 0; i < n; i++)
			for(j := i + 1; j <= n; j++) {
				if(w[l-1][j] >= Big)
					continue;
				ln := pre[j] - pre[i] + gap * (j - i - 1);
				if(ln < w[l-1][j])
					ln = w[l-1][j];
				if(ln < w[l][i])
					w[l][i] = ln;
			}
	best := Big;
	for(l = 1; l <= nl; l++)
		if(w[l][0] < best)
			best = w[l][0];
	return best;
}

# an item's baseline from its margin box's top: its first line's, or,
# with none, its border box's bottom (Align 3 §9.1)
itembase(k: ref Box): int
{
	if(unturned(k)) {
		(ok, by) := lastbaseline(k);
		if(!ok)
			by = k.h;
		return k.mt + k.h - by;
	}
	(ok, by) := firstbaseline(k);
	if(!ok) {
		by = k.h;
		if(turning && k.orth != nil && !vert(k.orth.st.wmode))
			by = 0;	# a horizontal box's, at its left (line-under) edge: its top until turned over
		else if(turning && k.orth == nil && k.st.wmode == Style->WMvlr && k.st.torient == 2)
			by = 0;	# and sideways vertical-lr's, as its lines'
		else if(k.orth == nil)
			by = synthbase(k);
	}
	return k.mt + by;
}

# k's used align-self, in a flex container b
selfalign(k, b: ref Box): int
{
	al := k.st.alignself;
	if(al == Style->ALauto)
		al = b.st.alignitems;
	if(al == Style->ALnormal)
		al = Style->ALstretch;
	return al;
}

# a box's border-box main size from a length, or -1
# min-content, max-content or fit-content: in the block axis, the
# content's height
contentkw(v: Len): int
{
	return (v.kind == Style->Lmin || v.kind == Style->Lmax || v.kind == Style->Lfit) && !zlen(v);
}

mainsize(k: ref Box, v: Len, row, avail: int): int
{
	if(row)
		return specw(k, v, avail);
	return spech(k, v, avail);
}

# an absolutely positioned child of a flex container is not an item:
# order does not move it
orderof(k: ref Box): int
{
	if(isabs(k))
		return 0;
	return k.st.order;
}

# a flex container's children in order-modified document order
# (a stable sort by order)
byorder(kids: array of ref Box): array of ref Box
{
	a := array[len kids] of ref Box;
	a[0:] = kids;
	for(i := 1; i < len a; i++)
		for(j := i; j > 0 && orderof(a[j]) < orderof(a[j-1]); j--)
			(a[j], a[j-1]) = (a[j-1], a[j]);
	return a;
}

# a collapsed flex item's strut, or -1
strutof(k: ref Box): int
{
	for(s := fstrut; s != nil; s = tl s)
		if((hd s).t0 == k)
			return (hd s).t1;
	return -1;
}

layflex(l: ref L, b: ref Box, cbw, cbh: int)
{
	st := b.st;
	row := st.flexdir < 2;
	rev := st.flexdir == 1 || st.flexdir == 3;
	if(row && st.dirrtl)
		rev = !rev;	# main-start is the right (§5.1)
	wrap := st.flexwrap != 0;
	cw := b.w - hextra(b);
	if(cw < 0)
		cw = 0;
	sh := specheight(b, cbh);
	ch := -1;
	ratfloor := 0;	# a height from the ratio that the content may push past (flex-aspect-ratio-040)
	if(sh >= 0)
		ch = clamph(b, sh, cbh) - vextra(b);
	else if(st.height.kind == Style->Lauto && (rh := ratioh(b, b.w)) >= 0) {
		# from its width through its ratio: definite (Sizing 4 §5.3;
		# flex-aspect-ratio-007, flex-aspect-ratio-cross-size-001),
		# the automatic minimum keeping the content in at the end
		ch = clamph(b, rh, cbh) - vextra(b);
		ratfloor = st.minheight.kind == Style->Lauto && !isscroller(b) && !(st.flexdir >= 2 && st.flexwrap != 0);
	}
	# the main and cross space; a column's main size is definite only
	# when its height is (§9.2), the space to flex into may come from
	# max-height as well
	maindef := cw;
	mainavail := cw;
	if(!row) {
		maindef = ch;
		mainavail = ch;
		if(mainavail < 0 && st.flexwrap != 0) {	# (to break lines: one line flexes into its content's size, clamped after: flexbox-sizing-vert-001)
			mx := spech(b, st.maxheight, cbh);
			if(mx >= 0)
				mainavail = mx - vextra(b);
		}
	}
	gapmain := res(st.colgap, cw);
	gapcross := res(st.rowgap, nz(ch));	# a row gap's percentage is of the height, none while it is not known (gap-percentage-wrap)
	if(!row) {
		(gapmain, gapcross) = (gapcross, gapmain);
		if(st.rowgap.kind == Style->Lnormal)
			gapmain = 0;
	}
	if(st.colgap.kind == Style->Lnormal && row)
		gapmain = 0;
	if(st.rowgap.kind == Style->Lnormal && row)
		gapcross = 0;

	# items, in order-modified document order
	items: list of ref Fi;
	n := 0;
	collapsed := 0;	# items with visibility: collapse
	again := 0;	# laid out again, the collapsed items struts
	for(i := 0; i < len b.kids; i++)
		if(!isabs(b.kids[i]) && b.kids[i].st.visibility == Style->Vcollapse) {
			collapsed++;
			if(strutof(b.kids[i]) >= 0)
				again = 1;
		}
	for(i = 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k)) {
			if(!again)
				pend(l, ref Abs(k, cbof(l, k), b, b.bl + b.pl, b.bt + b.pt, nil, 0, nil, icbof(k), 2 - row, 0, nil));
			continue;
		}
		items = ref Fi(k, 0.0, 0.0, 0.0, 0.0, -1.0, 0, 0, 0, 0) :: items;
		n++;
	}
	fa := array[n] of ref Fi;
	for(i = n-1; i >= 0; i--) {
		fa[i] = hd items;
		items = tl items;
	}
	for(i = 1; i < n; i++)
		for(j := i; j > 0 && fa[j].box.st.order < fa[j-1].box.st.order; j--)
			(fa[j], fa[j-1]) = (fa[j-1], fa[j]);
	# the children too: order-modified document order is also the
	# painting order (§5.4); absolutely positioned children are not
	# items and keep their places
	for(i = 1; i < len b.kids; i++)
		for(m := i; m > 0 && orderof(b.kids[m]) < orderof(b.kids[m-1]); m--)
			(b.kids[m], b.kids[m-1]) = (b.kids[m-1], b.kids[m]);

	# flex base sizes and hypothetical main sizes (§9.2)
	for(i = 0; i < n; i++) {
		fi := fa[i];
		k := fi.box;
		edges(k, cw);
		if(k.st.ml.kind == Style->Lauto) k.ml = 0;
		if(k.st.mr.kind == Style->Lauto) k.mr = 0;
		if(k.st.mt.kind == Style->Lauto) k.mt = 0;
		if(k.st.mb.kind == Style->Lauto) k.mb = 0;
		if(row)
			fi.mm = k.ml + k.mr;
		else
			fi.mm = k.mt + k.mb;
		ks := k.st;
		base := -1;
		basis := ks.basis;
		ownbasis := basis.kind != Style->Lauto;
		if(basis.kind == Style->Lauto) {
			if(row)
				basis = ks.width;
			else
				basis = ks.height;
		}
		# an orthogonal item stretched to the line: its lines as long
		# as the line is tall (row-explicit-placement-008-ref)
		(osb, osh) := (stretchbox, stretchbh);
		if(row && (k.orth != nil || k.kind == Kflex && ks.flexdir >= 2 && ks.flexwrap != 0) && ch >= 0 && !wrap && flexstretched(k, st) && ks.height.kind == Style->Lauto)
			(stretchbox, stretchbh) = (k, ch - k.mt - k.mb);	# (a wrapping column one packs its columns into it: col-wrap-009)
		if(basis.kind != Style->Lauto && basis.kind != Style->Lcontent) {
			base = mainsize(k, basis, row, maindef);
			if(base >= 0 && k.orth != nil && ownbasis && !k.orth.st.borderbox) {
				# an orthogonal shell is its element's border box: a
				# content-box basis is its content's (flexbox-mbp-horiz-003v)
				is := k.orth.st;
				# (its block axis, y in its own frame, is the parent's inline axis)
				if(row)
					base += ir(padres(is.pt) + padres(is.pb)) + is.bt + is.bb;
				else
					base += ir(padres(is.pl) + padres(is.pr)) + is.bl + is.br;
			}
		}
		if(!row && k.kind == Ktable && base >= 0) {
			# a table's height, or basis, is its table box's: its
			# captions are the item's too (table-as-item-stretch-cross-size-5,
			# table-as-item-inflexible-in-column-2)
			k.w = flexcrossw(k, b, cw);
			contentheightof(l, k, cw);
			for(cpl := tgrid(curdoc, k).captions; cpl != nil; cpl = tl cpl)
				base += (hd cpl).h + (hd cpl).mt + (hd cpl).mb;
		}
		contenth := -1;	# a column item's content height, once known
		# a row item with an aspect ratio and a definite height, its
		# own or the line's it stretches to, has its content size
		# through the ratio (§9.2.3 B, §9.8 1; flex-aspect-ratio-009)
		rath := -1;
		if(row && ks.aspect > 0.0 && k.kind != Kreplaced) {
			if((sh := spech(k, ks.height, ch)) >= 0)
				rath = clamph(k, sh, ch);
			else if(ch >= 0 && !wrap && flexstretched(k, st))
				rath = clamph(k, ch - k.mt - k.mb, ch);
		}
		if(base < 0 && rath >= 0)
			base = transferred(k, rath);
		if(base < 0 && row && k.kind == Kreplaced && k.orth == nil && ks.height.kind == Style->Lauto &&
		   ch >= 0 && !wrap && flexstretched(k, st) && (ar := aspectn(k)) > 0.0) {
			# an image stretched to a definite line: its width at that
			# height (§9.2.3 B; relayout-intrinsic-block-size)
			if((sh := clamph(k, ch - k.mt - k.mb, ch) - vextra(k)) >= 0)
				base = ir(real sh * ar) + hextra(k);
		}
		if(base < 0 && row && k.kind == Kreplaced && k.orth == nil && ks.height.kind == Style->Lstretch &&
		   ch >= 0 && (sh0 := spech(k, ks.height, ch)) >= 0 && (sar := aspectn(k)) > 0.0) {
			# a stretch height is definite: the width through the
			# ratio (stretch/flexbox-flex-base-size-002)
			if((ssh := clamph(k, sh0, ch) - vextra(k)) >= 0)
				base = ir(real ssh * sar) + hextra(k);
		}
		if(base < 0 && row && k.kind == Kreplaced && k.svg && k.orth == nil && k.iw <= 0 && k.ih <= 0 && k.iratio > 0.0 && cw >= 0 && ks.height.kind == Style->Lauto)
		{
			base = cw - fi.mm;	# a ratio and no size: as wide as there is room, less its margins (Sizing 3 §5.1; svg-root-as-flex-item-003)
			if(ks.maxheight.kind != Style->Lnone && (mh := spech(k, ks.maxheight, ch)) >= 0 && (mw := ir(real (mh - vextra(k)) * k.iratio) + hextra(k)) < base)
				base = mw;	# a max-height transferred through the ratio (flex-aspect-ratio-img-row-015)
		}
		if(base < 0) {
			# content size
			if(row) {
				# its percentage heights are of the container's
				# while it is measured (intrinsic-percent-replaced-004)
				opcth := pcth;
				pcth = ch;
				if(ch >= 0 && !wrap && flexstretched(k, st) && heightmatters(k)) {
					# stretched to the line: as tall as it, which its
					# percentage heights see (intrinsic-percent-replaced-026)
					pcthbox = k;
					pcthval = ch - k.mt - k.mb - vextra(k);
				}
				mx: int;
				if(ks.basis.kind == Style->Lcontent) {
					# its content's size, not its width's, measured
					# afresh (flexbox-flex-basis-content-001a)
					onw := nowidth;
					nowidth = k;
					(nil, mx) = intrinsic1(k);
					nowidth = onw;
				} else
					(nil, mx) = intrinsic(k);
				pcthbox = nil;
				pcth = opcth;
				base = mx - mgs(k);
				if(ks.aspect > 0.0 && k.kind != Kreplaced)
					base = ratiobound(k, base, ch);	# its min- and max-height through the ratio (flex-aspect-ratio-039)
			} else {
				# a replaced item's min- and max-height are not in its
				# base size: they clamp it after, not its width through
				# the ratio (flex-aspect-ratio-img-column-012)
				ost := k.st;
				if(k.kind == Kreplaced && k.orth == nil && (ks.minheight.kind != Style->Lauto || ks.maxheight.kind != Style->Lnone)) {
					k.st = ref *ks;
					k.st.minheight = Style->Len(Style->Lauto, 0.0, 0.0, nil);
					k.st.maxheight = Style->Len(Style->Lnone, 0.0, 0.0, nil);
				}
				k.w = flexcrossw(k, b, cw);
				base = contenth = contentheightof(l, k, cw);
				k.st = ost;
				if(ks.aspect > 0.0 && k.kind != Kreplaced)
					base = ratioboundh(k, base, cw);	# its min- and max-width through the ratio
			}
		}
		(stretchbox, stretchbh) = (osb, osh);
		fi.base = real base;
		# automatic minimum size: the min-content size
		mnv := ks.minwidth;
		mxv := ks.maxwidth;
		if(!row) {
			mnv = ks.minheight;
			mxv = ks.maxheight;
		}
		minm := mainsize(k, mnv, row, maindef);
		if(!row && minm < 0 && contentkw(mnv)) {
			# min-height: min-content and kin: a column item's
			# content height (flex-item-min-height-min-content)
			if(contenth < 0) {
				k.w = flexcrossw(k, b, cw);
				contenth = contentheightof(l, k, cw);
			}
			minm = contenth;
		}
		if(minm < 0) {
			minm = 0;
			# (overflow: clip does not take the minimum away, Overflow 3 §3.1)
			if(mnv.kind == Style->Lauto && seethrough(ks.overflowx) && seethrough(ks.overflowy)) {
				if(row) {
					# the content size suggestion: its content's, not
					# its width's (Flexbox §4.5)
					nowidth = k;
					opcth := pcth;
					pcth = ch;	# as for its base size (intrinsic-percent-replaced-024)
					if(ch >= 0 && !wrap && flexstretched(k, st) && heightmatters(k)) {
						pcthbox = k;
						pcthval = ch - k.mt - k.mb - vextra(k);
					}
					(mn, nil) := intrinsic1(k);
					pcthbox = nil;
					pcth = opcth;
					nowidth = nil;
					minm = mn - mgs(k);
					if(rath >= 0)
						minm = transferred(k, rath);	# its min-content size through the ratio
					else if(k.kind == Kreplaced && ks.height.kind == Style->Lauto && ch >= 0 && !wrap &&
					   flexstretched(k, st) && (ar := aspectn(k)) > 0.0) {
						# an image stretched to the line: its width at
						# that height (flex-minimum-width-flex-items-013)
						sh := clamph(k, ch - k.mt - k.mb, ch) - vextra(k);
						if(sh >= 0)
							minm = ir(real sh * ar) + hextra(k);
					} else if(k.kind == Kreplaced && ks.height.kind == Style->Lstretch && ch >= 0 &&
					   (sh0 := spech(k, ks.height, ch)) >= 0 && (sar := aspectn(k)) > 0.0) {
						# a stretch height is definite: the transferred
						# size suggestion (stretch/flexbox-auto-minimum-002)
						if((ssh := clamph(k, sh0, ch) - vextra(k)) >= 0)
							minm = ir(real ssh * sar) + hextra(k);
					}
					else if(ks.aspect > 0.0 && k.kind != Kreplaced)
						minm = ratiobound(k, minm, ch);	# clamped by the min- and max-height through it (§4.5)
					# no larger than a definite specified size
					if((sw := specw(k, ks.width, mainavail)) >= 0 && sw < minm)
						minm = sw;
					if(zlen(mnv))
						minm = zapply(k, mnv, minm);	# calc-size(auto, ...)
				} else {
					if(contenth < 0) {
						k.w = flexcrossw(k, b, cw);
						contenth = contentheightof(l, k, cw);
					}
					minm = contenth;
					if(ks.aspect > 0.0 && k.kind != Kreplaced)
						minm = ratioboundh(k, minm, cw);
					if((sh := spech(k, ks.height, maindef)) >= 0 && sh < minm)
						minm = sh;
					if(zlen(mnv))
						minm = zapplyv(k, mnv, minm);
				}
			}
		}
		if(row && k.kind == Ktable && ks.width.kind == Style->Lauto) {
			# a table shrinks no narrower than its content, whatever
			# its min-width (table-as-item-fixed-min-width-3)
			(tmn, nil) := intrinsic(k);
			if(tmn - mgs(k) > minm)
				minm = tmn - mgs(k);
		}
		if(row && minm < hextra(k))
			minm = hextra(k);
		if(!row && minm < vextra(k))
			minm = vextra(k);
		fi.minm = real minm;
		if(!row && k.kind == Ktable) {
			# a table is no shorter than its rows, whatever its
			# min-height (table-as-item-min-content-height-1)
			if(contenth < 0) {
				k.w = flexcrossw(k, b, cw);
				contenth = contentheightof(l, k, cw);
			}
			if(real contenth > fi.minm)
				fi.minm = real contenth;
		}
		if(mxv.kind != Style->Lnone) {
			fi.maxm = real mainsize(k, mxv, row, maindef);
			if(!row && fi.maxm < 0.0 && contentkw(mxv)) {
				if(contenth < 0) {
					k.w = flexcrossw(k, b, cw);
					contenth = contentheightof(l, k, cw);
				}
				fi.maxm = real contenth;	# (flex-item-max-height-min-content)
			}
		}
		if(mnv.kind == Style->Lauto && fi.maxm >= 0.0 && fi.minm > fi.maxm)
			fi.minm = fi.maxm;	# the automatic minimum is clamped by a definite maximum (§4.5; auto-margins-002)
		fi.hyp = clampr(fi.base, fi.minm, fi.maxm);
		if(again && ks.visibility == Style->Vcollapse) {
			# a strut: no main size, no margins (§4.4)
			(fi.base, fi.hyp, fi.minm, fi.maxm) = (0.0, 0.0, 0.0, 0.0);
			fi.mm = 0;
			(k.ml, k.mr, k.mt, k.mb) = (0, 0, 0, 0);
		}
	}

	# flex lines (§9.3)
	lines: list of ref Fline;
	st0 := 0;
	used := 0.0;
	# (the margins margin-trim takes off a line's first and last item
	# do not count against the line: flex-row-inline-multiline)
	trimstart := b.st.margintrim & 4;
	trimend := b.st.margintrim & 8;
	if(!row) {
		trimstart = b.st.margintrim & 1;
		trimend = b.st.margintrim & 2;
	}
	for(i = 0; i < n; i++) {
		k := fa[i].box;
		(ms, me) := (k.ml, k.mr);
		if(!row)
			(ms, me) = (k.mt, k.mb);
		outer := fa[i].hyp + real fa[i].mm;
		if(st.flexbalance && outer < 0.0)
			outer = 0.0;	# (floored at zero to count a balance's lines)
		need := outer;
		if(trimend)
			need -= real me;
		if(i > st0) {
			outer += real gapmain;
			need += real gapmain;
		} else if(trimstart) {
			outer -= real ms;
			need -= real ms;
		}
		if(wrap && i > st0 && mainavail >= 0 && used + need > real mainavail + 0.5) {
			lines = ref Fline(fa[st0:i], 0, 0, 0, 0, 0, 0) :: lines;
			st0 = i;
			used = fa[i].hyp + real fa[i].mm;
			if(st.flexbalance && used < 0.0)
				used = 0.0;
			if(trimstart)
				used -= real ms;
		} else
			used += outer;
	}
	if(n > 0 || lines == nil)
		lines = ref Fline(fa[st0:n], 0, 0, 0, 0, 0, 0) :: lines;
	# (as many as wrapping makes, or flex-line-count, as many as there
	# are items at most: Flexbox 2 §6.1)
	if(st.flexbalance && st.flexwrap != 0 && n <= Maxbalanceitems &&
	   (nbl := max(len lines, min(st.flexlines, n))) > 1) {
		room := mainavail;
		if(room < 0) {
			# no room given: as long as the longest line of the
			# narrowest balance
			sl: list of int;
			for(i = 0; i < n; i++)
				sl = max(ir(fa[i].hyp) + fa[i].mm, 0) :: sl;
			room = narrowestlines(sl, gapmain, nbl);
		}
		if((bl := flexbalance(fa[0:n], nbl, gapmain, room)) != nil)
			lines = bl;
	}
	la := array[len lines] of ref Fline;
	for(i = len la - 1; i >= 0; i--) {
		la[i] = hd lines;
		lines = tl lines;
	}
	# margin-trim: the items' margins at the container's edges go
	# (Box 4 §4.2): on the main axis the first and last item of each
	# line, on the cross axis every item of the first and last line
	if(b.st.margintrim != 0)
		for(i = 0; i < len la; i++) {
			ln := la[i];
			for(j := 0; j < len ln.items; j++) {
				k := ln.items[j].box;
				mainfirst := j == 0;
				mainlast := j == len ln.items - 1;
				crossfirst := i == 0;
				crosslast := i == len la - 1;
				if(row) {
					if(mainfirst && b.st.margintrim & 4) k.ml = 0;
					if(mainlast && b.st.margintrim & 8) k.mr = 0;
					if(crossfirst && b.st.margintrim & 1) k.mt = 0;
					if(crosslast && b.st.margintrim & 2) k.mb = 0;
					ln.items[j].mm = k.ml + k.mr;
				} else {
					if(mainfirst && b.st.margintrim & 1) k.mt = 0;
					if(mainlast && b.st.margintrim & 2) k.mb = 0;
					if(crossfirst && b.st.margintrim & 4) k.ml = 0;
					if(crosslast && b.st.margintrim & 8) k.mr = 0;
					ln.items[j].mm = k.mt + k.mb;
				}
			}
		}

	# resolve flexible lengths (§9.7), then lay each item out at its size
	usedmain := 0;
	for(i = 0; i < len la; i++) {
		ln := la[i];
		avail := mainavail;
		clamped := 0;	# a min-height or max-height gave the column its height
		if(avail < 0) {
			# indefinite (a column with auto height): sizes are hypothetical
			avail = 0;
			for(j := 0; j < len ln.items; j++)
				avail += ir(ln.items[j].hyp) + ln.items[j].mm;
			avail += gapmain * nz(len ln.items - 1);
			# then the container's min-height and max-height (§9.2 step 4)
			ca := clamph(b, avail + vextra(b), cbh) - vextra(b);
			if(!row && len la == 1 && zlen(st.height) && st.height.kind == Style->Lauto)
				ca = clamph(b, zapplyv(b, st.height, ca + vextra(b)), cbh) - vextra(b);	# height: calc-size(auto, ...) of that: the items flex into it, in one line (calc-size-flex-008)
			clamped = !row && !wrap && ca > avail;	# (a max-height's leaves its items' heights indefinite: percentage-heights-015)
			avail = ca;
		}
		resolveflex(ln.items, real (avail - gapmain * nz(len ln.items - 1)));
		{
			# a row's items are as wide as their edges, each rounded
			# where it falls, apart: 53.5 and 16.5 are 54 and 16, not
			# 54 and 17 (Chromium snaps each edge; flexbox-overflow-horiz-002);
			# a reversed row's from its left, its last item
			# (flexbox-mbp-horiz-001-reverse)
			xs := 0.0;
			for(jj := 0; jj < len ln.items; jj++) {
				j := jj;
				if(rev)
					j = len ln.items - 1 - jj;
				fi := ln.items[j];
				e := xs + fi.main;
				fi.main = real (ir(e) - ir(xs));
				xs = e + real (fi.mm + gapmain);
			}
			# (a column's the same, down it: flexbox-basic-block-vert-001)
		}
		cross := 0;
		for(j := 0; j < len ln.items; j++) {
			fi := ln.items[j];
			k := fi.box;
			m := ir(fi.main);
			if(row) {
				k.w = m;
				hch := -1;
				if(ch >= 0 && !wrap)
					hch = ch;
				# only measured when it will be stretched, and so laid out again
				m0 := flexstretched(k, st) && heightmatters(k);
				measuring += m0;
				layblock(l, k, cw, hch, nil, 0, 0);
				measuring -= m0;
				fi.cross = k.h + k.mt + k.mb;
			} else {
				# its main size definite as the container's is (§9.8):
				# what its content's percentage heights see while its
				# width is measured (intrinsic-percent-replaced-017)
				(opb, opv) := (pcthbox, pcthval);
				if(ch >= 0) {
					pcthbox = k;
					pcthval = max(0, m - vextra(k));
				}
				k.w = flexcrossw(k, b, cw);
				(pcthbox, pcthval) = (opb, opv);
				ks0 := k.st;
				if(ks0.width.kind == Style->Lauto && (wrap || !flexstretchedw(k, st))) {
					# its cross size from the main size it flexed to,
					# through its ratio (§9.4 step 7; flex-aspect-ratio-013, -024)
					if(ks0.aspect > 0.0 && k.kind != Kreplaced) {
						if((rw := transferred(k, m)) >= 0)
							k.w = clampw(k, rw, cw);
					} else if(k.kind == Kreplaced && k.orth == nil && (ar := aspectn(k)) > 0.0)
						k.w = clampw(k, ir(real (m - vextra(k)) * ar) + hextra(k), cw);
				}
				# a column item's main size is definite for its content
				# only when the container's is (§9.8)
				# ... or when the item cannot flex from a definite basis,
				# which fixes its size as surely
				ks := k.st;
				fixedmain := ks.grow == 0.0 && ks.shrink == 0.0 &&
					(ks.basis.kind == Style->Lpx || ks.basis.kind == Style->Lauto && ks.height.kind == Style->Lpx);
				outer := imposed;
				outerh := imposedh;
				# (a column its min-height or max-height sizes: its items are as
				# tall as they flex to, for their own content too, as Chrome has
				# it; Vercel's hero, flex-1 columns in a column of min-height:
				# min(100svh - ..., 1100px), kept their content's height)
				oa := asauto;
				if(ch >= 0 || fixedmain || clamped ||
				   ks.height.kind != Style->Lauto && specheight(k, -1) >= 0 && specheight(k, -1) != m) {
					# (a height of its own flexed to another: the flexed one,
					# flex-minimum-height-flex-items-029)
					imposed = k;
					imposedh = m;
				} else if(ks.basis.kind != Style->Lauto && !(ks.basis.kind == Style->Lpx && ks.basis.pct == 0.0))
					asauto = k;	# its basis, not its height, sized it: an indefinite height (percentage-heights-016)
				layblock(l, k, cw, m, nil, 0, 0);
				imposed = outer;
				imposedh = outerh;
				asauto = oa;
				k.h = m;
				fi.cross = k.w + k.ml + k.mr;
			}
			if(again && (sv := strutof(k)) >= 0)
				fi.cross = sv;
			if(fi.cross > cross)
				cross = fi.cross;
		}
		if(row) {
			# the items aligned by their baselines share one, and the
			# line is tall enough for them so (§9.4 step 8)
			above := 0;
			below := 0;
			nb := 0;
			for(j = 0; j < len ln.items; j++) {
				k := ln.items[j].box;
				if(selfalign(k, b) != Style->ALbaseline || k.st.mt.kind == Style->Lauto || k.st.mb.kind == Style->Lauto ||
				   again && k.st.visibility == Style->Vcollapse)
					continue;	# (a strut has its line's size already)
				ib := itembase(k);
				if(nb == 0 || ib > above)
					above = ib;
				if(nb == 0 || ln.items[j].cross - ib > below)
					below = ln.items[j].cross - ib;
				nb++;
			}
			if(nb > 0) {
				ln.base = above;
				ln.below = below;
				if(above + below > cross)
					cross = above + below;
			}
			# and those by their last baselines, from the line's end
			nb = 0;
			for(j = 0; j < len ln.items; j++) {
				k := ln.items[j].box;
				if(selfalign(k, b) != Style->ALlastbaseline || k.st.mt.kind == Style->Lauto || k.st.mb.kind == Style->Lauto ||
				   again && k.st.visibility == Style->Vcollapse)
					continue;
				ib := itemlastbase(k);
				if(nb == 0 || ib > ln.lbelow)
					ln.lbelow = ib;
				if(nb == 0 || ln.items[j].cross - ib > ln.labove)
					ln.labove = ln.items[j].cross - ib;
				nb++;
			}
			if(nb > 0 && ln.labove + ln.lbelow > cross)
				cross = ln.labove + ln.lbelow;
		}
		# a single line in a definite cross size takes all of it
		if(len la == 1 && !wrap) {
			if(row && ch >= 0)
				cross = ch;
			if(!row)
				cross = cw;
		}
		ln.cross = cross;
		tot := 0;
		for(j = 0; j < len ln.items; j++)
			tot += ir(ln.items[j].main) + ln.items[j].mm;
		tot += gapmain * nz(len ln.items - 1);
		if(tot > usedmain)
			usedmain = tot;
	}

	# the container's cross size
	crosssum := 0;
	for(i = 0; i < len la; i++)
		crosssum += la[i].cross;
	crosssum += gapcross * nz(len la - 1);
	containercross := crosssum;
	if(row && ch >= 0)
		containercross = ch;
	if(row && ch < 0 && crosssum == 0 && nitems(la) == 0 && editroot(b))
		crosssum = ir(lineheight(st, face(st)));	# an editable container has a line if it is empty (flex-container-line-if-empty-vertical-writing-mode)
	if(row && ch < 0)	# auto height: still bound by min- and max-height
		containercross = clamph(b, crosssum + vextra(b), cbh) - vextra(b);
	if(!row)
		containercross = cw;
	if(len la == 1 && !wrap)	# a single line fills the container (§9.4 step 8)
		la[0].cross = containercross;

	# align-content: distribute extra cross space among lines (§9.4.15)
	ac := st.aligncontent;
	if(ac == Style->ALflowstart)	# a flex container's flow-start and flow-end are flex-start and flex-end (Align 3; flow-start-flow-end-wrap-reverse)
		ac = Style->ALstart;
	else if(ac == Style->ALflowend)
		ac = Style->ALend;
	free := containercross - crosssum;
	# the shares are fractions of a pixel, laid out exactly and each
	# line's place rounded, so no error builds up (align-content-004)
	roff := 0.0;
	between := 0.0;
	if(len la > 1 || wrap) {
		case ac {
		Style->ALnormal or Style->ALstretch =>
			if(free > 0 && len la > 0) {
				for(i = len la - 1; i >= 0; i--)
					la[i].cross += int (real free * real (i+1) / real len la) - int (real free * real i / real len la);
			}
		Style->ALend or Style->ALflowend =>
			roff = real free;
		Style->ALcenter =>
			roff = real free / 2.0;
		Style->ALbetween =>
			if(len la > 1)
				between = real free / real (len la - 1);
		Style->ALaround =>
			between = real free / real nz1(len la);
			roff = between / 2.0;
		Style->ALevenly =>
			between = real free / real (len la + 1);
			roff = between;
		}
		if(between < 0.0)
			between = 0.0;
	}
	if(collapsed && !again) {
		# each collapsed item leaves its line's cross size as a strut,
		# and the container is laid out again (§9.4 step 15)
		for(i = 0; i < len la; i++)
			for(j := 0; j < len la[i].items; j++)
				if((k := la[i].items[j].box).st.visibility == Style->Vcollapse)
					fstrut = (k, la[i].cross) :: fstrut;
		layflex(l, b, cbw, cbh);
		o: list of (ref Box, int);
		for(; fstrut != nil; fstrut = tl fstrut)
			if((hd fstrut).t0.parent != b)
				o = hd fstrut :: o;
		fstrut = o;
		return;
	}
	rpos := roff;
	# in a column, each line's text where its true place would put it
	# (stretched lines' shares exact): the fraction past its rounded one
	lfr := array[len la] of { * => 0.0 };
	ex := roff;
	for(i = 0; i < len la; i++) {
		la[i].pos = int math->floor(rpos + 0.5);
		lfr[i] = ex - real la[i].pos;
		rpos += real (la[i].cross + gapcross) + between;
		ex += real (la[i].cross + gapcross) + between;
		if((ac == Style->ALnormal || ac == Style->ALstretch) && free > 0 && (len la > 1 || wrap))
			ex += lu(real free / real len la) - real (int (real free * real (i+1) / real len la) - int (real free * real i / real len la));
	}
	off := int math->floor(roff + 0.5);
	# wrap-reverse: the lines run from the cross end (§5.2); so do
	# they in a column container whose direction is rtl, whose cross
	# start is the right; both at once cancel
	wrapr := st.flexwrap == 2;
	if(free < 0 && (st.safe & 1)) {
		# safe: the lines overflow, so they align to the start and spill
		# past the end edge, whichever way they run (Box Alignment 3 §4.4)
		for(i = 0; i < len la; i++)
			la[i].pos -= off;
		off = 0;
	} else if(wrapr != (!row && st.dirrtl))
		for(i = 0; i < len la; i++) {
			la[i].pos = containercross - la[i].pos - la[i].cross;
			lfr[i] = 0.0;
		}

	# main-axis alignment (§9.5) and cross-axis alignment (§9.6)
	for(i = 0; i < len la; i++) {
		ln := la[i];
		nit := len ln.items;
		space := 0;
		if(row)
			space = cw;
		else if(ch >= 0)
			space = ch;
		else
			space = clamph(b, usedmain + vextra(b), cbh) - vextra(b);	# auto, within min-height and max-height
		used2 := gapmain * nz(nit - 1);
		autos := 0;
		for(j := 0; j < nit; j++) {
			fi := ln.items[j];
			used2 += ir(fi.main) + fi.mm;
			ks := fi.box.st;
			if(row) {
				if(ks.ml.kind == Style->Lauto) autos++;
				if(ks.mr.kind == Style->Lauto) autos++;
			} else {
				if(ks.mt.kind == Style->Lauto) autos++;
				if(ks.mb.kind == Style->Lauto) autos++;
			}
		}
		freem := space - used2;
		start := 0;
		gap := gapmain;
		if(autos > 0 && freem > 0) {
			# auto margins take the free space
			# in equal shares, each edge where the exact one rounds to
			# (flexbox-margin-auto-horiz-001: 160px in three, 53 54 53)
			na := 0;
			share := array[2] of int;
			for(j = 0; j < nit; j++) {
				k := ln.items[j].box;
				ks := k.st;
				for(e := 0; e < 2; e++) {
					auto := 0;
					if(row && e == 0)
						auto = ks.ml.kind == Style->Lauto;
					else if(row)
						auto = ks.mr.kind == Style->Lauto;
					else if(e == 0)
						auto = ks.mt.kind == Style->Lauto;
					else
						auto = ks.mb.kind == Style->Lauto;
					share[e] = -1;
					if(auto) {
						share[e] = ir(real freem * real (na+1) / real autos) - ir(real freem * real na / real autos);
						na++;
					}
				}
				if(row) {
					if(share[0] >= 0) k.ml = share[0];
					if(share[1] >= 0) k.mr = share[1];
					ln.items[j].mm = k.ml + k.mr;
				} else {
					if(share[0] >= 0) k.mt = share[0];
					if(share[1] >= 0) k.mb = share[1];
					ln.items[j].mm = k.mt + k.mb;
				}
			}
			freem = 0;
		}
		# Items are placed as if the direction were forward, and a
		# reversed line is then mirrored in its space: that reverses
		# both the order and the justification at once.
		jc := st.justifycontent;
		if((st.flexdir == 1 || st.flexdir == 3) && st.safe & 32) {
			# start and end are the writing mode's: a reversed line's
			# far end (flexbox_justifycontent-start)
			if(jc == Style->ALstart)
				jc = Style->ALend;
			else if(jc == Style->ALend)
				jc = Style->ALstart;
		}
		if(freem < 0 && (st.safe & 2)) {
			# safe: overflow past the end edge; the start is the
			# writing mode's, a reversed line's far end (Align 3 §4.4)
			jc = Style->ALstart;
			if(rev)
				jc = Style->ALend;
		}
		# in fractions of a pixel, each position rounded, so that the
		# shares of the free space do not pile their remainders up
		rstart := real start;
		rgap := real gap;
		lrcol := !row && (st.wmode == Style->WMvlr || st.wmode == Style->WMslr);
		case jc {
		Style->ALend or Style->ALflowend =>
			rstart = real freem;
		Style->ALright =>
			# physical: the end of a row, the start of a reversed one
			# (the line is mirrored after placing); in a column, left and
			# right are start (Align 3 §5.1), but for a vertical column,
			# whose main axis is across: its left-to-right block's end,
			# its right-to-left block's start (justify-content-sideways-001)
			if(row && !rev || !row && rev != lrcol)
				rstart = real freem;	# (a column's start is its top, the end of a reversed one)
		Style->ALleft =>
			if(rev != (!row && vert(st.wmode) && !lrcol))
				rstart = real freem;
		Style->ALcenter =>
			rstart = real freem / 2.0;
		Style->ALbetween =>
			if(nit > 1 && freem > 0)
				rgap += real freem / real (nit - 1);
		Style->ALaround =>
			if(freem > 0) {
				rgap += real freem / real nz1(nit);
				rstart = real freem / real nz1(nit) / 2.0;
			}
		Style->ALevenly =>
			if(freem > 0) {
				rgap += real freem / real (nit + 1);
				rstart = real freem / real (nit + 1);
			}
		}
		# along a row, each item where the ones before would end
		# unrounded, as inline-blocks on a line (boxfrac), its text
		# to the fraction
		# The free space is less in fact by what the items were rounded
		# by: shared out as it is (auto margins, justify-content)
		mp := rstart;
		acc := 0.0;	# what the items before were rounded by, less the free space's share of it
		agap := 0.0;	# the share of each gap
		if(row && !rev) {
			# (less what the container was rounded by, where it is as
			# wide as its items: then there is no free space in fact)
			tot := -fitfrac(b, space);
			for(j = 0; j < nit; j++)
				tot += boxfracw(ln.items[j].box, ir(ln.items[j].main));
			if(autos > 0)
				;
			else if(freem > 0 || jc == Style->ALcenter || jc == Style->ALend || jc == Style->ALflowend || jc == Style->ALright)
				case jc {
				Style->ALend or Style->ALflowend or Style->ALright =>
					acc = -tot;
				Style->ALcenter =>
					acc = -tot / 2.0;
				Style->ALbetween =>
					if(nit > 1)
						agap = -tot / real (nit - 1);
				Style->ALaround =>
					agap = -tot / real nz1(nit);
					acc = agap / 2.0;
				Style->ALevenly =>
					agap = -tot / real (nit + 1);
					acc = agap;
				}
			seen := 0;
			for(j = 0; j < nit; j++) {
				fi := ln.items[j];
				ks := fi.box.st;
				if(autos > 0 && ks.ml.kind == Style->Lauto)
					seen++;
				a := acc - tot * real seen / real nz1(autos);
				fi.pos = ir(mp + a);
				fi.box.pfx = mp + a - real fi.pos - (mp - real ir(mp));
				mw := ir(fi.main);
				acc += boxfracw(fi.box, mw) + agap;
				if(autos > 0 && ks.mr.kind == Style->Lauto)
					seen++;
				mp += real (mw + fi.mm) + rgap;
			}
		} else
			for(j = 0; j < nit; j++) {
				fi := ln.items[j];
				fi.pos = ir(mp);
				fi.box.pfx = 0.0;
				mp += real (ir(fi.main) + fi.mm) + rgap;
			}
		if(rev) {
			racc := 0.0;	# packed at the end: what the items from there were rounded by
			if(row)
				racc = revfrac(b, space, nit);
			for(j = 0; j < nit; j++) {
				fi := ln.items[j];
				fi.pos = space - fi.pos - ir(fi.main) - fi.mm;
				if(row && autos == 0 && (freem <= 0 || jc == Style->ALstart || jc == Style->ALflowstart || jc == Style->ALnormal)) {
					racc -= boxfracw(fi.box, ir(fi.main));
					p := real fi.pos + racc;
					fi.pos = ir(p);
					fi.box.pfx = p - real fi.pos;
				}
			}
		}
		for(j = 0; j < nit; j++) {
			fi := ln.items[j];
			k := fi.box;
			ks := k.st;
			al := ks.alignself;
			if(al == Style->ALauto)
				al = st.alignitems;
			if(al == Style->ALnormal)
				al = Style->ALstretch;
			else if(al == Style->ALflowstart)	# (flex-start, flex-end: flow-start-flow-end-wrap-reverse)
				al = Style->ALstart;
			else if(al == Style->ALflowend)
				al = Style->ALend;
			# no baseline across a column: the baseline items as a group,
			# their starts together, at the line's cross start, which
			# wrap-reverse moves (align-baseline)
			# (an item written across the column has a baseline in it)
			colb := !row && k.orth == nil && vert(ks.wmode) == vert(st.wmode);
			basefb := colb && (wrapr || st.dirrtl) && al == Style->ALbaseline;	# (the cross start the right: flexbox-align-self-vert-rtl-003)
			if(colb && al == Style->ALbaseline)
				al = Style->ALstart;
			else if(colb && al == Style->ALlastbaseline)
				al = Style->ALend;
			wmal := 0;	# start or end, the writing mode's, which wrap-reverse leaves (flexbox-align-self-baseline-horiz-008-ref)
			if(ks.alignself == Style->ALauto)
				wmal = st.safe & (4 << 4);
			else
				wmal = ks.safe & (4 << 4);
			if(wrapr && !wmal) {	# cross-start and cross-end change places too
				if(al == Style->ALstart)
					al = Style->ALend;
				else if(al == Style->ALend)
					al = Style->ALstart;
			}
			kst := ks;
			if(k.orth != nil)
				kst = k.orth.st;	# (its own writing mode's: grid's gridspalign)
			sfrom := kst;
			if(kst.alignself == Style->ALauto)
				sfrom = st;
			if(!wrapr && st.wmode == Style->WMhtb && sfrom.safe & (4 << 8) && (al == Style->ALstart || al == Style->ALend)) {
				# self-start and self-end: the item's own start across
				# the line, the bottom of an upward vertical item, the
				# right of a right-to-left one or of vertical-rl's
				# block (flexbox-align-self-horiz-002)
				flip := 0;
				if(row)
					flip = vert(kst.wmode) && kst.dirrtl;
				else if(vert(kst.wmode))
					flip = (kst.wmode == Style->WMvrl || kst.wmode == Style->WMsrl) != st.dirrtl;
				else
					flip = kst.dirrtl != st.dirrtl;
				if(flip) {
					if(al == Style->ALstart)
						al = Style->ALend;
					else
						al = Style->ALstart;
				}
			}
			if(!row && st.dirrtl) {
				# a column whose direction is rtl: its cross start is
				# the right (flexbox_rtl-direction); with wrap-reverse
				# the two cancel
				if(al == Style->ALstart)
					al = Style->ALend;
				else if(al == Style->ALend)
					al = Style->ALstart;
				else if(al == Style->ALstretch && !wrapr)
					al = Style->ALend;	# (where it does not stretch)
			}
			lc := ln.cross;
			cpos := 0;
			if(row) {
				if(al == Style->ALstretch && ks.height.kind == Style->Lauto &&
				   ks.mt.kind != Style->Lauto && ks.mb.kind != Style->Lauto) {
					hch := -1;
					if(ch >= 0 && !wrap)
						hch = ch;
					imposeh(l, k, clamph(k, lc - k.mt - k.mb, ch), cw, hch);
				}
				outer := k.h + k.mt + k.mb;
				if(ks.mt.kind == Style->Lauto && ks.mb.kind == Style->Lauto)
					cpos = (lc - outer)/2;
				else if(ks.mt.kind == Style->Lauto)
					cpos = lc - outer;
				else if(ks.mb.kind == Style->Lauto && lc >= outer)
					cpos = 0;	# the auto margin takes the room, whatever the alignment (§8.1; flexbox-align-self-horiz-005)
				else if(al == Style->ALbaseline && ks.mb.kind != Style->Lauto) {
					cpos = ln.base - itembase(k);
					if(wrapr)	# the group at the line's cross start, its bottom
						cpos += lc - ln.base - ln.below;
				}
				else if(al == Style->ALlastbaseline && ks.mt.kind != Style->Lauto) {
					# the group at the line's end, or its start in wrap-reverse
					cpos = max(lc - ln.lbelow, ln.labove) + itemlastbase(k) - outer;	# (safe)
					if(wrapr)
						cpos = ln.labove + itemlastbase(k) - outer;
				}
				else {
					cpos = crossoff(al, lc, outer);
					if(outer > lc && itemsafe(b, k))
						cpos = 0;	# safe: an item that overflows its line at the line's start
				}
				k.x = b.bl + b.pl + fi.pos + k.ml;
				k.y = b.bt + b.pt + ln.pos + cpos + k.mt;
				crossautos(k, ks.mt.kind == Style->Lauto, ks.mb.kind == Style->Lauto, cpos, lc - outer, 1);
			} else {
				if(al == Style->ALstretch && ks.width.kind == Style->Lauto &&
				   ks.ml.kind != Style->Lauto && ks.mr.kind != Style->Lauto) {
					nw := clampw(k, lc - k.ml - k.mr, cw);
					if(k.kind == Ktable && nw < k.w)
						nw = k.w;	# no narrower than its columns (table-as-item-stretch-cross-size-4)
					if(nw != k.w && wrap) {
						# measured fit-content: laid out again at the line's size
						k.w = nw;
						h0 := k.h;
						(oi, oih) := (imposed, imposedh);
						(imposed, imposedh) = (k, h0);
						layblock(l, k, cw, h0, nil, 0, 0);
						(imposed, imposedh) = (oi, oih);
						k.h = h0;
					}
					k.w = nw;
				} else if(wrap && ks.width.kind == Style->Lauto && k.kind != Kreplaced && k.kind != Ktable && lc > k.w + k.ml + k.mr) {
					# fit-content, measured in the container first, is
					# fit again into its line once the line is known, its
					# main size kept (align-self-016; csswg-drafts#11784)
					(mn, mx) := intrinsic(k);
					nw := clampw(k, fit(mn, mx, lc) - mgs(k), cw);
					if(nw > k.w) {
						k.w = nw;
						h0 := k.h;
						(oi, oih) := (imposed, imposedh);
						(imposed, imposedh) = (k, h0);
						layblock(l, k, cw, h0, nil, 0, 0);
						(imposed, imposedh) = (oi, oih);
						k.h = h0;
						k.w = nw;
					}
				}
				outer := k.w + k.ml + k.mr;
				k.pfx = lfr[i];	# (where its line's true place puts it)
				if(ks.ml.kind == Style->Lauto && ks.mr.kind == Style->Lauto) {
					cpos = (lc - outer)/2;
					if(cpos > 0 && st.dirrtl)
						(cpos, k.pfx) = centrefrac(b, k, cw, lc - outer, lfr[i]);
				} else if(ks.ml.kind == Style->Lauto && lc >= outer)
					cpos = lc - outer;
				else if(ks.mr.kind == Style->Lauto && lc >= outer)
					cpos = 0;
				else if(basefb) {
					bmax := 0;
					for(jj := 0; jj < nit; jj++) {
						kk := ln.items[jj].box;
						ka := kk.st.alignself;
						if(ka == Style->ALauto)
							ka = st.alignitems;
						if(ka == Style->ALbaseline && kk.st.ml.kind != Style->Lauto && kk.st.mr.kind != Style->Lauto)
							bmax = max(bmax, kk.w + kk.ml + kk.mr);
					}
					cpos = lc - bmax;
				} else {
					cpos = crossoff(al, lc, outer);
					if(outer > lc && itemsafe(b, k))
						cpos = 0;
					if(cpos == lc - outer && cpos != 0)
						k.pfx = fitfrac(b, cw) - boxfrac(k);	# at the end, the container's unrounded: its text from its unrounded width there, as a right float's
					else if(al == Style->ALcenter && cpos > 0 && st.dirrtl)
						(cpos, k.pfx) = centrefrac(b, k, cw, lc - outer, lfr[i]);
				}
				k.x = b.bl + b.pl + ln.pos + cpos + k.ml;
				k.y = b.bt + b.pt + fi.pos + k.mt;
				crossautos(k, ks.ml.kind == Style->Lauto, ks.mr.kind == Style->Lauto, cpos, lc - outer, 0);
			}
			relative(k, cw, ch);
		}
	}
	# the container's height
	h := sh;
	if(h < 0) {
		if(row)
			h = containercross + vextra(b);
		else
			h = usedmain + vextra(b);
		if((c := containh(b)) >= 0)
			h = c;
		if((fill := quirkfill(l, b, cbh)) > h)
			h = fill;
	}
	if(ratfloor) {
		# the automatic minimum: no shorter than its items reach
		for(i = 0; i < len b.kids; i++) {
			k := b.kids[i];
			if(isabs(k))
				continue;
			if((e := k.y + k.h + k.mb + b.pb + b.bb) > h)
				h = e;
		}
	}
	b.h = clamph(b, h, cbh);
}

# an item centred across a right-to-left column's line: on the unrounded
# widths, the box at the nearest pixel, its text the fraction from
# there, as an inline-block centred in a right-to-left line is
# (flexbox-align-self-vert-rtl-001; a left-to-right one truncated, as
# its line's is: flexbox-align-self-vert-001)
centrefrac(b, k: ref Box, cw, free: int, lf: real): (int, real)
{
	cr := (real free + fitfrac(b, cw) - boxfrac(k)) / 2.0;
	cpos := int math->floor(cr + 0.5);
	return (cpos, lf + cr - real cpos);
}

crossoff(al, space, outer: int): int
{
	case al {
	Style->ALend or Style->ALright or Style->ALflowend =>
		return space - outer;
	Style->ALcenter =>
		return (space - outer)/2;
	}
	return 0;
}

clampr(v, mn, mx: real): real
{
	if(mx >= 0.0 && v > mx)
		v = mx;
	if(v < mn)
		v = mn;
	return v;
}

# a flex item's auto margins across, once it is placed: the used
# values, which getComputedStyle reports (auto-margins-001); free is
# what its line had over its outer size, cpos where it was put
crossautos(k: ref Box, sauto, eauto, cpos, free, row: int)
{
	if(free <= 0 || !sauto && !eauto)
		return;
	(s, e) := (0, 0);
	if(sauto && eauto)
		(s, e) = (cpos, free - cpos);
	else if(sauto)
		s = free;
	else
		e = free;
	if(row) {
		if(sauto) k.mt = s;
		if(eauto) k.mb = e;
	} else {
		if(sauto) k.ml = s;
		if(eauto) k.mr = e;
	}
}

# the width of an item in a column flex container: stretched to the
# container, or fit to its content
flexcrossw(k, b: ref Box, cw: int): int
{
	ks := k.st;
	w := specw(k, ks.width, cw);
	if(w >= 0)
		return clampw(k, w, cw);
	al := ks.alignself;
	if(al == Style->ALauto)
		al = b.st.alignitems;
	# stretched, it is the line's cross size, which in a single line is
	# the container's; across several lines it is measured fit-content
	# first, the lines sized from that (§9.4 step 7; gap-007)
	if((al == Style->ALnormal || al == Style->ALstretch) && b.st.flexwrap == 0 &&
	   ks.ml.kind != Style->Lauto && ks.mr.kind != Style->Lauto) {	# (an auto margin takes the room: not stretched, auto-margins-003)
		w = clampw(k, cw - k.ml - k.mr, cw);
		if(k.kind == Ktable) {
			# a table is never narrower than its content
			# (table-as-item-stretch-cross-size-4)
			(mn, nil) := intrinsic(k);
			if(mn - mgs(k) > w)
				w = mn - mgs(k);
		}
		return w;
	}
	(mn, mx) := intrinsic(k);
	if(k.kind == Kreplaced && k.svg && k.iw == 0 && k.ih == 0)
		mn = mgs(k);	# no natural width: the default size is contained in the room there is (Images 3 §4.3; align-items-007)
	room := cw;
	bs := b.st;
	if(bs.flexdir >= 2 && bs.flexbalance && bs.flexwrap != 0 && bs.flexlines > 1 && cw > 0) {
		# balanced into columns: measured in a column's share of the
		# width (balance-available-size-001)
		g := 0;
		if(bs.colgap.kind != Style->Lnormal)
			g = res(bs.colgap, cw);
		room = max((cw - g * (bs.flexlines - 1)) / bs.flexlines, 0);
	}
	return clampw(k, fit(mn, mx, room) - mgs(k), cw);
}

# §9.7: grow or shrink items to fill avail, freezing those that hit a limit
resolveflex(items: array of ref Fi, avail: real)
{
	n := len items;
	if(n == 0)
		return;
	sum := 0.0;
	for(i := 0; i < n; i++)
		sum += items[i].hyp + real items[i].mm;
	grow := sum < avail;
	for(i = 0; i < n; i++) {
		fi := items[i];
		fi.frozen = 0;
		ks := fi.box.st;
		if(grow && ks.grow == 0.0 || !grow && ks.shrink == 0.0 ||
		   grow && fi.base > fi.hyp || !grow && fi.base < fi.hyp) {
			fi.frozen = 1;
			fi.main = fi.hyp;
		} else
			fi.main = fi.base;
	}
	initfree := 0.0;
	for(iter := 0; iter < n + 2; iter++) {
		free := avail;
		factor := 0.0;
		unfrozen := 0;
		for(i = 0; i < n; i++) {
			fi := items[i];
			if(fi.frozen)
				free -= fi.main + real fi.mm;
			else {
				free -= fi.base + real fi.mm;
				unfrozen++;
				if(grow)
					factor += fi.box.st.grow;
				else
					factor += fi.box.st.shrink * fi.base;
			}
		}
		if(unfrozen == 0)
			break;
		if(iter == 0)
			initfree = free;
		# flex factors summing to less than 1 take only that share of
		# the initial free space, where that is less (§9.7 4b;
		# flex-shrink-008)
		f := 0.0;
		for(i = 0; i < n; i++)
			if(!items[i].frozen) {
				if(grow)
					f += items[i].box.st.grow;
				else
					f += items[i].box.st.shrink;
			}
		if(f < 1.0 && f > 0.0 && math->fabs(initfree * f) < math->fabs(free))
			free = initfree * f;
		viol := 0.0;
		for(i = 0; i < n; i++) {
			fi := items[i];
			if(fi.frozen)
				continue;
			t := fi.base;
			if(factor > 0.0) {
				if(grow)
					t += free * fi.box.st.grow / factor;
				else
					t += free * fi.box.st.shrink * fi.base / factor;
			}
			c := clampr(t, fi.minm, fi.maxm);
			if(c < 0.0)
				c = 0.0;
			viol += c - t;
			fi.main = c;
		}
		# freeze the violators of the direction of the total violation
		done := 1;
		for(i = 0; i < n; i++) {
			fi := items[i];
			if(fi.frozen)
				continue;
			t := fi.base;
			if(factor > 0.0) {
				if(grow)
					t += free * fi.box.st.grow / factor;
				else
					t += free * fi.box.st.shrink * fi.base / factor;
			}
			if(viol == 0.0 || viol > 0.0 && fi.main > t || viol < 0.0 && fi.main < t)
				fi.frozen = 1;
			else
				done = 0;
		}
		if(done)
			break;
	}
}

# ---- grid layout (CSS Grid 1) ----

# a track sizing function's two ends
Tfixed, Tpct, Tfr, Tauto, Tmin, Tmax, Tfit: con iota;	# Tfit: fit-content(v), max-content no wider than v

Tsz: adt {
	kind:	int;
	v:	real;		# px, percent or fr
};

Track: adt {
	lo, hi:	Tsz;		# minmax(lo, hi); a plain size has lo == hi
	base:	real;		# the track's size as it is worked out
	limit:	real;		# growth limit (-1: infinite)
	fit:	int;		# from an auto-fit repeat: 1, or 2 once collapsed for want of items (§7.2.3.2)
	endp:	int;		# where it ends, set with its position by trackpos: the next track's start less the gutter and any distributed space
	fc:	int;		# fit-content() of a percentage
};

Gi: adt {
	box:	ref Box;
	r0, r1, c0, c1:	int;	# lines, 0-based: rows r0..r1-1, columns c0..c1-1
	extra:	int;		# added to its contribution: a subgrid's edges, for the items at them
	empty:	int;		# contributes nothing but extra: a subgrid's edge with no item in that track
	lead, trail:	int;	# of a subgrid's item, rows: the subgrids' edges between its parent's area and its own
};

# the size a track function names, or Tauto if it is not one
tavail := -1;	# what tracks() lays the template out in: a calc()'s percentages are of it
tsz(t: ref Tok): (int, Tsz)
{
	case t.kind {
	Css->Kfunction =>
		case t.s {
		"calc" or "min" or "max" or "clamp" =>
			# px and percentages both (style made the rest px):
			# against the grid's width, or auto where it is not
			# known yet (Grid 2 §7.2.1)
			(ok, l) := style->tracklen(t);
			if(!ok)
				return (0, Tsz(Tauto, 0.0));
			if(l.kind == Style->Lpx && l.pct == 0.0)
				return (1, Tsz(Tfixed, l.px));
			if(tavail < 0)
				return (1, Tsz(Tauto, 0.0));
			v := l.resolve(real tavail);
			if(v < 0.0)
				v = 0.0;
			return (1, Tsz(Tfixed, v));
		}
	Css->Kdimension =>
		if(t.s == "fr")
			return (1, Tsz(Tfr, t.n));
		if(t.s == "px")
			return (1, Tsz(Tfixed, t.n));
	Css->Kpercent =>
		return (1, Tsz(Tpct, t.n));
	Css->Knumber =>
		if(t.n == 0.0)
			return (1, Tsz(Tfixed, 0.0));
	Css->Kident =>
		case lower(t.s) {
		"auto" => return (1, Tsz(Tauto, 0.0));
		"min-content" => return (1, Tsz(Tmin, 0.0));
		"max-content" => return (1, Tsz(Tmax, 0.0));
		}
	}
	return (0, Tsz(Tauto, 0.0));
}

# one track from a token: a size, minmax() or fit-content()
track(t: ref Tok): ref Track
{
	if(t.kind == Css->Kfunction) {
		a := commas(t.kids);
		case t.s {
		"minmax" =>
			if(len a != 2)
				return nil;
			x := nows(hd a);
			y := nows(hd tl a);
			if(len x != 1 || len y != 1)
				return nil;
			(ok1, lo) := tsz(x[0]);
			(ok2, hi) := tsz(y[0]);
			if(!ok1 || !ok2)
				return nil;
			if(lo.kind == Tfr)
				lo = Tsz(Tauto, 0.0);
			return ref Track(lo, hi, 0.0, 0.0, 0, 0, 0);
		"fit-content" =>
			x := nows(t.kids);
			if(len x != 1)
				return nil;
			(ok, hi) := tsz(x[0]);
			if(!ok)
				return nil;
			if(hi.kind == Tfixed)
				hi = Tsz(Tfit, hi.v);
			else if(hi.kind == Tauto)
				hi = Tsz(Tmax, 0.0);	# a calc() of a percentage of a size not known (-002)
			return ref Track(Tsz(Tauto, 0.0), hi, 0.0, 0.0, 0, 0, hi.kind == Tpct);
		"calc" or "min" or "max" or "clamp" =>
			;	# a size: below
		* =>
			return nil;
		}
	}
	(ok, sz) := tsz(t);
	if(!ok)
		return nil;
	lo := sz;
	if(sz.kind == Tfr)
		lo = Tsz(Tauto, 0.0);	# 1fr is minmax(auto, 1fr)
	return ref Track(lo, sz, 0.0, 0.0, 0, 0, 0);
}

# what an intrinsically sized track in an auto-repeat counts as when
# the repetitions are counted: grid lanes set it to the smallest
# contribution an item makes to a lane (Grid 3 §5.1)
repsize := 0.0;
repmin := 0.0;	# and a min-content one
replanes := 0;	# while lanes count them
repforce := 0;	# an auto-repeat's count, set (lanesrep)
repceil := 0;	# avail is a minimum: the fewest repetitions that reach it

# the content width of b's parent where its width is a length in
# pixels, so definite whatever is being measured; else -1
fixedcbw(b: ref Box): int
{
	p := b.parent;
	while(p != nil && p.kind == Kinline)
		p = p.parent;
	if(p == nil || isabs(b) || (v := p.st.width).kind != Style->Lpx || v.pct != 0.0)
		return -1;
	w := ir(v.px);
	if(p.st.borderbox)
		w -= p.bl + p.br + p.pl + p.pr;
	return max(0, w);
}

# The content-box minimum of an auto-repeat's axis when its size is not
# definite: its min-width (min-height), or the other's through the
# aspect ratio, so that the repetitions are the fewest that fill it
# (Grid 2 §7.2.3.2; grid-auto-repeat-aspect-ratio-001); -1 for none
repfloor(b: ref Box, col, cbh: int): int
{
	m := -1;
	mw := -1;
	mh := -1;
	# lengths alone: an intrinsic minimum is measured through this
	if(b.st.minwidth.kind == Style->Lpx || b.st.minwidth.kind == Style->Lcalc)
		mw = specw(b, b.st.minwidth, fixedcbw(b));	# (a percentage of a width given in pixels: grid-auto-repeat-dynamic-001)
	if(b.st.minheight.kind == Style->Lpx || b.st.minheight.kind == Style->Lcalc)
		mh = spech(b, b.st.minheight, cbh);	# (a percentage of a definite height: grid-auto-repeat-aspect-ratio-002)
	if(col) {
		m = mw;
		if(mh > 0 && (w := ratiow(b, mh)) > m)
			m = w;
		if(m >= 0)
			m -= hextra(b);
	} else {
		m = mh;
		if(mw > 0 && (h := ratioh(b, mw)) > m)
			m = h;
		if(m >= 0)
			m -= vextra(b);
	}
	if(m <= 0)
		return -1;
	return m;
}

# The size an auto-repeat of intrinsic lanes is counted at (repsize,
# repmin): a hypothetical layout of the template, its repeat taken
# 2 + (largest span - 2)/(its tracks) times, every item as if
# auto-placed: an item's contribution in each place it could land, less
# the fixed tracks and gaps there, shared among the intrinsic ones
# (Grid 3 §3.1.1; column-auto-repeat-auto-029)
lanesrep(tmpl: array of ref Tok, avail, gap: int, kmn, kmin, span: array of int)
{
	replanes = 0;
	if(len kmn == 0)
		return;
	most := 1;
	for(i := 0; i < len span; i++)
		if(span[i] > most)
			most = span[i];
	repforce = 1;
	(t1, nil) := tracks(tmpl, avail, gap);
	repforce = 2;
	(t2, nil) := tracks(tmpl, avail, gap);
	nr := len t2 - len t1;
	t := t1;
	if(nr > 0) {
		repforce = (2 * nr + most - 2) / nr;
		(t, nil) = tracks(tmpl, avail, gap);
	}
	repforce = 0;
	n := len t;
	fx := array[n] of {* => -1.0};
	for(i = 0; i < n; i++)
		if(t[i].lo.kind == Tfixed && t[i].hi.kind == Tfixed)
			fx[i] = t[i].hi.v;
	got := 0;
	for(i = 0; i < len kmn; i++) {
		s := span[i];
		if(s < 1)
			s = 1;
		if(s > n)
			s = n;
		for(j := 0; j + s <= n || j == 0; j++) {
			f := 0.0;
			ni := 0;
			for(m := j; m < j + s && m < n; m++)
				if(fx[m] >= 0.0)
					f += fx[m];
				else
					ni++;
			if(n == 0)
				ni = s;
			if(ni == 0)
				continue;
			per := (real (kmn[i] - gap * (s - 1)) - f) / real ni;
			pmin := (real (kmin[i] - gap * (s - 1)) - f) / real ni;
			if(!got || per > repsize)
				repsize = per;
			if(!got || pmin > repmin)
				repmin = pmin;
			got = 1;
		}
	}
	if(repsize < 1.0)	# none narrower than a pixel (column-auto-repeat-auto-028)
		repsize = 1.0;
	if(repmin < 1.0)
		repmin = 1.0;
	replanes = got;
}

# tracks at a minimum size, or at avail when it has none
tracksmin(v: array of ref Tok, avail, gap, floor: int): (array of ref Track, array of list of string)
{
	if(floor <= 0)
		return tracks(v, avail, gap);
	repceil = 1;
	(a, n) := tracks(v, floor, gap);
	repceil = 0;
	return (a, n);
}

# A track list, with repeat() expanded (auto-fill/auto-fit against
# avail) and line names collected: names[i] are the names of line i.
tracks(v: array of ref Tok, avail, gap: int): (array of ref Track, array of list of string)
{
	outeravail := tavail;
	if(avail >= 0)
		tavail = avail;
	if(!autorepok(v, gap)) {
		tavail = outeravail;
		return (array[0] of ref Track, array[1] of list of string);	# none
	}
	(a, n) := tracks1(v, avail, gap);
	tavail = outeravail;
	return (a, n);
}

# what the tracks of v other than the auto-repeat at v[ri] leave of
# avail, each with its gap: the repetitions fill the rest (Grid 2
# §7.2.3.2; grid-positioned-descendant-auto-fill-tracks-002)
autorepleft(v: array of ref Tok, ri, avail, gap: int): int
{
	if(avail <= 0)
		return avail;
	x := array[len v - 1] of ref Tok;
	x[0:] = v[0:ri];
	x[ri:] = v[ri+1:];
	(rt, nil) := tracks1(x, -1, gap);
	for(k := 0; k < len rt; k++) {
		sz := rt[k].hi;
		if(sz.kind != Tfixed && sz.kind != Tpct)
			sz = rt[k].lo;
		else if(sz.kind == Tfixed && rt[k].lo.kind == Tfixed && rt[k].lo.v > sz.v)
			sz = rt[k].lo;
		case sz.kind {
		Tfixed => avail -= int sz.v;
		Tpct => avail -= int (sz.v * real tavail / 100.0);
		}
		avail -= gap;
	}
	return avail;
}

# a track list with an auto-repeat has one, and every other track in it
# fixed (<auto-track-list>, Grid 2 §7.2.2); else it is invalid
autorepok(v: array of ref Tok, gap: int): int
{
	nauto := 0;
	others: list of ref Track;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Css->Kws || t.kind == Css->Kblock)
			continue;
		if(t.kind == Css->Kfunction && t.s == "repeat") {
			a := commas(t.kids);
			if(len a >= 1 && len (cnt := nows(hd a)) == 1 && cnt[0].kind == Css->Kident) {
				nauto++;
				continue;
			}
			(rt, nil) := tracks1(array[1] of {t}, -1, gap);
			for(j := 0; j < len rt; j++)
				others = rt[j] :: others;
			continue;
		}
		if((tr := track(t)) != nil)
			others = tr :: others;
	}
	if(nauto == 0)
		return 1;
	if(nauto > 1)
		return 0;
	for(; others != nil; others = tl others) {
		tr := hd others;
		if(tr.lo.kind != Tfixed && tr.lo.kind != Tpct && tr.hi.kind != Tfixed && tr.hi.kind != Tpct)
			return 0;
	}
	return 1;
}

tracks1(v: array of ref Tok, avail, gap: int): (array of ref Track, array of list of string)
{
	tlist: list of ref Track;
	names: list of (int, string);
	nt := 0;
	for(i := 0; i < len v; i++) {
		t := v[i];
		case t.kind {
		Css->Kws =>
			continue;
		Css->Kblock =>
			if(t.s == "[")
				for(k := 0; k < len t.kids; k++)
					if(t.kids[k].kind == Css->Kident)
						names = (nt, t.kids[k].s) :: names;
			continue;
		Css->Kfunction =>
			if(t.s == "repeat") {
				a := commas(t.kids);
				if(len a < 2)
					continue;
				cnt := nows(hd a);
				if(len cnt != 1)
					continue;
				rest := tl a;
				# the repeated part is everything after the first comma
				x := array[0] of ref Tok;
				for(r := rest; r != nil; r = tl r) {
					if(len x > 0) {
						y := array[len x + 1 + len hd r] of ref Tok;
						y[0:] = x;
						y[len x] = ref Tok(Css->Kcomma, ",", 0.0, 0, nil);
						y[len x + 1:] = hd r;
						x = y;
					} else
						x = hd r;
				}
				(rt, rn) := tracks(x, -1, gap);
				if(len rt == 0)
					continue;
				reps := 1;
				if(cnt[0].kind == Css->Knumber) {
					reps = int cnt[0].n;
					if(reps < 1)
						reps = 1;
					if(reps * len rt > MAXTRACKS)
						reps = MAXTRACKS / len rt;
				} else if(cnt[0].kind == Css->Kident) {
					# auto-fill, auto-fit: as many as fit
					per := 0.0;
					for(k := 0; k < len rt; k++) {
						sz := rt[k].hi;
						if(sz.kind != Tfixed && sz.kind != Tpct && sz.kind != Tfit)
							sz = rt[k].lo;
						else if(sz.kind == Tfixed && rt[k].lo.kind == Tfixed && rt[k].lo.v > sz.v)
							sz = rt[k].lo;	# a maximum under the minimum is the minimum (grid-auto-repeat-minmax)
						case sz.kind {
						Tfit =>
							if(replanes) {	# max-content, no wider than v
								f := repsize;
								if(f > sz.v)
									f = sz.v;
								if(f < repmin)
									f = repmin;
								per += f;
							}
							else
								per += sz.v;
						Tmin =>
							if(replanes)
								per += repmin;
							else
								per += repsize;
						Tfixed => per += sz.v;
						Tpct => per += sz.v * real avail / 100.0;
						* => per += repsize;
						}
					}
					per += real (gap * len rt);
					left := autorepleft(v, i, avail, gap);
					reps = 1;
					if(left > 0 && per > 0.0 && repceil) {
						reps = int ((real left + real gap) / per);
						if(real reps * per < real left + real gap - 0.01)
							reps++;
					} else if(left > 0 && per > 0.0)
						reps = int ((real left + real gap) / per - 0.4999);
					if(reps < 1)
						reps = 1;
					if(repforce > 0)
						reps = repforce;
					if(reps * len rt > MAXTRACKS)
						reps = MAXTRACKS / len rt;
				}
				fit := cnt[0].kind == Css->Kident && (cnt[0].s == "auto-fit" || cnt[0].s == "AUTO-FIT");
				for(k := 0; k < reps; k++) {
					for(m := 0; m < len rt; m++) {
						for(nl := rn[m]; nl != nil; nl = tl nl)
							names = (nt, hd nl) :: names;
						c := ref *rt[m];
						c.fit = fit;
						tlist = c :: tlist;
						nt++;
					}
					# the names after its last track end each
					# repetition, on the line the next one's first
					# names share (grid-auto-repeat-multiple-values-004)
					if(len rn > len rt)
						for(nl := rn[len rt]; nl != nil; nl = tl nl)
							names = (nt, hd nl) :: names;
				}
				continue;
			}
		}
		tr := track(t);
		if(tr != nil) {
			tlist = tr :: tlist;
			nt++;
		}
	}
	a := array[nt] of ref Track;
	for(i = nt - 1; i >= 0; i--) {
		a[i] = hd tlist;
		tlist = tl tlist;
	}
	n := array[nt + 1] of list of string;
	for(; names != nil; names = tl names) {
		(at, nm) := hd names;
		if(at <= nt)
			n[at] = nm :: n[at];
	}
	return (a, n);
}

# an auto-fit repeat's tracks that no item occupies collapse: no size,
# and the gutters around them join (Grid 2 §7.2.3.2)
collapsefit(t: array of ref Track, items: array of ref Gi, cols: int)
{
	for(i := 0; i < len t; i++) {
		if(t[i].fit != 1)
			continue;
		used := 0;
		for(j := 0; j < len items && !used; j++) {
			(a0, a1) := (items[j].c0, items[j].c1);
			if(!cols)
				(a0, a1) = (items[j].r0, items[j].r1);
			if(a0 <= i && i < a1)
				used = 1;
		}
		if(!used) {
			t[i].fit = 2;
			t[i].lo = Tsz(Tfixed, 0.0);
			t[i].hi = Tsz(Tfixed, 0.0);
		}
	}
}

anypct(t: array of ref Track): int
{
	for(i := 0; i < len t; i++)
		if(t[i].lo.kind == Tpct || t[i].hi.kind == Tpct)
			return 1;
	return 0;
}

# the gaps between n tracks, less those collapsed away
ngaps(t: array of ref Track): int
{
	n := 0;
	for(i := 0; i < len t; i++)
		if(t[i].fit != 2)
			n++;
	return nz(n - 1);
}

# the line a Gline names, 0-based, given the explicit grid's line names;
# -1 if auto
lineof(g: Style->Gline, names: array of list of string, ntracks: int, end: int): int
{
	if(g.name != nil && !g.span) {
		# the nth line so named (the first; from the end if negative);
		# past them, the implicit lines all have the name (§8.3)
		suffix := "-start";
		if(end)
			suffix = "-end";
		want := g.n;
		if(want == 0) {
			# a name alone: the first line named name-start (or
			# -end) if there is one, else the first named name
			for(i := 0; i < len names; i++)
				if(hasname(names[i], g.name + suffix, ""))
					return i;
			want = 1;
		}
		suffix = "";
		if(want > 0) {
			seen := 0;
			for(i := 0; i < len names; i++)
				if(hasname(names[i], g.name, suffix) && ++seen == want)
					return i;
			n := ntracks + want - seen;
			if(n > MAXTRACKS)
				n = MAXTRACKS;
			return n;
		}
		seen := 0;
		for(i := len names - 1; i >= 0; i--)
			if(hasname(names[i], g.name, suffix) && ++seen == -want)
				return i;
		if(gridraw)
			return -(-want - seen);	# the implicit lines before the grid have it too
		return 0;
	}
	if(g.span || g.n == 0) {
		if(gridraw)
			return AUTO;
		return -1;
	}
	if(g.n > 0) {
		if(g.n > MAXTRACKS)
			return MAXTRACKS - 1;
		return g.n - 1;
	}
	n := ntracks + 1 + g.n;	# -1 is the last line
	if(n < 0 && !gridraw)
		n = 0;
	if(n < -MAXTRACKS)
		n = -MAXTRACKS;
	return n;
}

# lines before the explicit grid (Grid 2 §8.3): while gridraw is set,
# lineof, namedspan and gridspan give them as negative numbers, and an
# automatic line as AUTO; gridplace then puts the implicit tracks they
# need first, and says how many in gridleadc and gridleadr
AUTO: con -(1<<30);
gridraw := 0;
wantlead := 0;
gridleadc, gridleadr: int;
isauto(x: int): int
{
	if(gridraw)
		return x == AUTO;
	return x < 0;
}

# names with the lines an area's edges name added
areanames(names: array of list of string, ars: list of (string, int, int, int, int), cols: int): array of list of string
{
	n := len names;
	for(a := ars; a != nil; a = tl a) {
		(nil, r0, r1, c0, c1) := hd a;
		if(cols)
			(r0, r1) = (c0, c1);
		if(r1 + 1 > n)
			n = r1 + 1;
	}
	nn := array[n] of list of string;
	nn[0:] = names;
	for(a = ars; a != nil; a = tl a) {
		(an, r0, r1, c0, c1) := hd a;
		if(cols)
			(r0, r1) = (c0, c1);
		nn[r0] = (an + "-start") :: nn[r0];
		nn[r1] = (an + "-end") :: nn[r1];
	}
	return nn;
}

clipnames(names: array of list of string, n: int): array of list of string
{
	if(len names <= n + 1)
		return names;
	nn := array[n + 1] of list of string;
	nn[0:] = names[0:n + 1];
	for(i := n + 1; i < len names; i++)
		for(l := names[i]; l != nil; l = tl l)
			nn[n] = hd l :: nn[n];
	return nn;
}

hasname(l: list of string, name, suffix: string): int
{
	for(; l != nil; l = tl l)
		if(hd l == name || hd l == name + suffix)
			return 1;
	return 0;
}

# the line n lines named so from line from, in direction dir (§8.3:
# "span a" counts lines with that name); past the grid, implicit lines
namedspan(names: array of list of string, from: int, name: string, n, dir, ntracks: int): int
{
	# only the implicit lines on the side searched toward have every
	# name: searching back from past the grid, those past it have none
	seen := 0;
	i := from + dir;
	if(dir < 0 && i >= len names)
		i = len names - 1;
	for(; i >= 0 && i < len names; i += dir)
		if(hasname(names[i], name, "") && ++seen == n)
			return i;
	if(dir < 0) {
		if(gridraw)
			return -(n - seen);
		return 0;
	}
	r := ntracks + n - seen;
	if(from + 1 > r)
		r = from + 1;
	if(r > MAXTRACKS)
		r = MAXTRACKS;
	return r;
}

# named areas as lines: (name, r0, r1, c0, c1)
areas(rows: array of string): list of (string, int, int, int, int)
{
	r: list of (string, int, int, int, int);
	for(i := 0; i < len rows; i++) {
		(nil, cells) := sys->tokenize(rows[i], " \t\n");
		j := 0;
		for(; cells != nil; cells = tl cells) {
			nm := hd cells;
			if(nm != "." && nm[0] != '.') {
				found := 0;
				nr: list of (string, int, int, int, int);
				for(a := r; a != nil; a = tl a) {
					(an, r0, r1, c0, c1) := hd a;
					if(an == nm) {
						found = 1;
						if(i+1 > r1) r1 = i+1;
						if(j+1 > c1) c1 = j+1;
						if(i < r0) r0 = i;
						if(j < c0) c0 = j;
					}
					nr = (an, r0, r1, c0, c1) :: nr;
				}
				r = nr;
				if(!found)
					r = (nm, i, i+1, j, j+1) :: r;
			}
			j++;
		}
	}
	return r;
}

laygrid(l: ref L, b: ref Box, cbw, cbh: int)
{
	if(islanes(b)) {
		laylanes(l, b, cbw, cbh);
		return;
	}
	st := b.st;
	cw := b.w - hextra(b);
	if(cw < 0)
		cw = 0;
	ratfloor := 0;
	sh := specheight(b, cbh);
	ch := -1;
	if(sh >= 0)
		ch = clamph(b, sh, cbh) - vextra(b);
	else if(st.height.kind == Style->Lauto && b.subrh == nil && (rh := ratioh(b, b.w)) >= 0) {
		# from its width through its ratio: definite, as a flex
		# container's is (grid-aspect-ratio-009); the automatic
		# minimum lets the content past it (grid-aspect-ratio-039)
		sh = clamph(b, rh, cbh);
		ch = sh - vextra(b);
		ratfloor = st.minheight.kind == Style->Lauto && !isscroller(b);
	} else if(st.height.kind == Style->Lauto && b.subrh == nil && (c := containh(b)) >= 0) {
		# size containment: its explicit intrinsic height is its height,
		# definite, the fr rows sharing it (contain-intrinsic-size-023)
		sh = clamph(b, c, cbh);
		ch = sh - vextra(b);
	}
	colgap := 0;
	rowgap := 0;
	if(st.colgap.kind != Style->Lnormal)
		colgap = res(st.colgap, cw);
	if(st.rowgap.kind != Style->Lnormal)
		rowgap = res(st.rowgap, nz(ch));
	# subgrid where the grid is none is none: its line names too (§9.1)
	gcols := st.gridcols;
	if(st.subcols && b.subcw == nil)
		gcols = nil;
	grows := st.gridrows;
	if(st.subrows && b.subrh == nil)
		grows = nil;
	(cols, colnames) := tracks(gcols, cw, colgap);
	rowfloor := -1;
	if(ch < 0)
		rowfloor = repfloor(b, 0, cbh);
	(rows, rownames) := tracksmin(grows, ch, rowgap, rowfloor);
	(ocnames, ornames) := (colnames, rownames);	# its own, for getComputedStyle
	# a subgrid's tracks in an axis are its parent's, as the parent
	# sized them (Grid 2 §9)
	if(b.subcw != nil)
		(cols, colnames, colgap, nil) = subowntracks(b, 1);
	if(b.subrh != nil) {
		own: array of int;
		(rows, rownames, rowgap, own) = subowntracks(b, 0);
		# its height is its tracks', whatever its properties say (§9.3)
		ch = rowgap * nz(len rows - 1);
		for(i := 0; i < len rows; i++)
			ch += own[i];
		sh = ch + vextra(b);
	}
	ncexp := len cols;
	nrexp := len rows;
	rowpct := anypct(rows) && b.subrh == nil;
	ars := areas(st.gridareas);
	for(a := ars; a != nil; a = tl a) {
		(nil, nil, r1, nil, c1) := hd a;
		if(c1 > len cols && b.subcw == nil)
			cols = growtracks(cols, c1, st.autocols, cw);
		if(r1 > len rows && b.subrh == nil)
			rows = growtracks(rows, r1, st.autorows, ch);
	}
	# a subgrid has its parent's and adds its own areas' (§9.5)
	if(ars != nil)
		colnames = areanames(colnames, ars, 1);
	if(ars != nil)
		rownames = areanames(rownames, ars, 0);
	# a subgrid's areas past its lines end at its last (line-names-008)
	if(b.subcw != nil)
		colnames = clipnames(colnames, len cols);
	if(b.subrh != nil)
		rownames = clipnames(rownames, len rows);
	# (a subgrid has no implicit grid)
	wantlead = b.subcw == nil && b.subrh == nil && !st.subcols && !st.subrows;
	(items, ncols, nrows) := gridplace(b, len cols, len rows, colnames, rownames, ars);
	wantlead = 0;
	(leadc, leadr) := (gridleadc, gridleadr);
	(xcnames, xrnames) := (colnames, rownames);	# the explicit grid's, which absolutely positioned children name
	if(leadc > 0) {
		cols = leadtracks(cols, leadc, st.autocols, cw);
		colnames = leadnames(colnames, leadc);
	}
	if(leadr > 0) {
		rows = leadtracks(rows, leadr, st.autorows, ch);
		rownames = leadnames(rownames, leadr);
	}
	cols = growtracks(cols, ncols, st.autocols, cw);
	rows = growtracks(rows, nrows, st.autorows, ch);
	collapsefit(cols, items, 1);
	collapsefit(rows, items, 0);

	# column sizes, then rows (laying items out at their column widths);
	# a subgrid in an axis stands aside for its items, and is told the
	# tracks it spans before it is laid out
	for(i := 0; i < len items; i++) {
		k := items[i].box;
		k.subcw = nil;
		k.subrh = nil;
		edges(k, 0);	# its margins are part of what it contributes, negative ones too (grid-items-contribution-negative-margins); percentages of an area not yet sized are 0
	}
	colsizing := subgridded(items, 1, colgap);
	(orows, orowsh, orowsgap) := (sizerows, sizerowsh, sizerowsgap);
	(sizerows, sizerowsh, sizerowsgap) = (rows, ch, rowgap);
	(nil, cshim) := colbaseshims(colsizing, len cols, st, 1, b.subbase, b.subbown);
	(smx, sown) := (cbmx, cbown);
	for(i = 0; i < len colsizing; i++)
		colsizing[i].extra += cshim[i];
	sizetracks(cols, colsizing, 1, cw, colgap, b);
	for(i = 0; i < len colsizing; i++)
		colsizing[i].extra -= cshim[i];
	(sizerows, sizerowsh, sizerowsgap) = (orows, orowsh, orowsgap);
	cpos := trackpos(cols, colgap, cw, st.justifycontent);
	for(i = 0; i < len items; i++) {
		g := items[i];
		k := g.box;
		edges(k, areaw(cols, cpos, g.c0, g.c1, colgap));
		if(b.st.margintrim != 0) {
			# margin-trim: the margins of items at the grid's edges go (Box 4 §4.2)
			if(g.c0 == 0 && b.st.margintrim & 4) k.ml = 0;
			if(g.c1 == ncols && b.st.margintrim & 8) k.mr = 0;
			if(g.r0 == 0 && b.st.margintrim & 1) k.mt = 0;
			if(g.r1 == nrows && b.st.margintrim & 2) k.mb = 0;
		}
		if(issubgrid(k, 1)) {
			k.subcw = subtracks(tracksizes(cols, g.c0, g.c1), k.ml + k.bl + k.pl, k.mr + k.br + k.pr);
			k.subcnames = mergenames(colnames, g.c0, g.c1, sublisting(k.st.gridcols, g.c1 - g.c0 + 1));
			k.subcgap = colgap;
			k.subcrev = k.st.dirrtl != effrtl(b) && !islanes(k) && !islanes(b);	# (grid lanes mirror their own)
			if(k.subcrev) {
				# its columns run the other way: its own order is the
				# parent's reversed, its start the parent's end (line-names-008)
				(sl, sr) := (k.ml + k.bl + k.pl, k.mr + k.br + k.pr);
				if(k.st.dirrtl)
					(sl, sr) = (sr, sl);
				k.subcw = subtracks(revints(tracksizes(cols, g.c0, g.c1)), sl, sr);
				nl := max(len colnames, len cols + 1);
				k.subcnames = mergenames(revnames(colnames, nl), nl - 1 - g.c1, nl - 1 - g.c0, sublisting(k.st.gridcols, g.c1 - g.c0 + 1));
			}
			(k.subbase, k.subbown) = subbaselines(k, g.c0, g.c1, smx, sown);
		}
	}
	# items' heights at their widths
	for(i = 0; i < len items; i++) {
		g := items[i];
		k := g.box;
		aw := areaw(cols, cpos, g.c0, g.c1, colgap);
		(sizerows, sizerowsh, sizerowsgap) = (rows, ch, rowgap);
		ra := rowarea(g.r0, g.r1);
		sizerows = nil;
		kp := pcth;
		pcth = ra;	# the rows it spans, where definite (§11.1 step 1; aspect-ratio-005); else none, not the grid's own container's (grid-aspect-ratio-043)
		k.w = gridw(k, aw, b);
		pcth = kp;
		layblock(l, k, aw, -1, nil, 0, 0);
	}
	# items aligned by baselines in a row share one: each is moved down
	# by what it lacks of the row's, and its row is that much taller
	# (Grid 2 §11.8; grid-self-baseline-changes-grid-area-size-*)
	rowsizing := subgridded(items, 0, rowgap);
	(rbase, nbase, rabove, shim) := baseshims(rowsizing, len rows, st);
	opshims := pshims;
	for(i = 0; i < len rowsizing; i++)
		if((bk := gridbaseline(rowsizing[i], st)) != 0 && rowsizing[i].r0 >= 0 && rowsizing[i].r0 < len rows)
			pshims = (rowsizing[i].box, bk, shim[i]) :: pshims;
	sizetracks(rows, rowsizing, 0, ch, rowgap, b);
	ghr := 0.0;	# summed unrounded, as trackpos places them
	for(i = 0; i < len rows; i++)
		ghr += rows[i].base;
	gh := ir(ghr) + rowgap * ngaps(rows);
	sfr := 0.0;
	for(i = 0; i < len rows; i++)
		if(rows[i].hi.kind == Tfr)
			sfr += rows[i].hi.v;
	if(ch < 0 && !rowpct && sfr > 0.0 && sfr < 1.0 && b.subrh == nil) {
		# flexible rows whose factors sum below 1: sized again in the
		# height the first sizing gave, as a definite one, where they
		# take their share of it (flex-sizing-rows-indefinite-height)
		(again, nil) := tracks(st.gridrows, gh, rowgap);
		again = growtracks(again, len rows, st.autorows, gh);
		collapsefit(again, items, 0);
		sizetracks(again, rowsizing, 0, gh, rowgap, b);
		rows = again;
	} else if(ch < 0 && rowpct) {
		# percentage rows in a container whose height they decide:
		# auto for that height, then resolved against it (§7.2.1)
		(again, nil) := tracks(st.gridrows, gh, rowgap);
		again = growtracks(again, len rows, st.autorows, gh);
		collapsefit(again, items, 0);
		sizetracks(again, rowsizing, 0, gh, rowgap, b);
		rows = again;
	}
	# an indefinite height with a definite minimum: auto rows stretch
	# to that (§12.8, grid-stretch-respects-min-size-001)
	if(ch < 0 && b.subrh == nil && (st.aligncontent == Style->ALnormal || st.aligncontent == Style->ALstretch) &&
	   (mnh := spech(b, st.minheight, -1) - vextra(b)) > gh) {
		na := 0;
		nfr := 0;
		for(i = 0; i < len rows; i++)
			if(rows[i].hi.kind == Tauto)
				na++;
			else if(rows[i].hi.kind == Tfr)
				nfr++;
		if(na > 0 && nfr == 0) {
			for(i = 0; i < len rows; i++)
				if(rows[i].hi.kind == Tauto)
					rows[i].base += real (mnh - gh) / real na;
			gh = mnh;
		}
	}
	for(i = 0; i < len rowsizing; i++)
		rowsizing[i].extra -= shim[i];
	if(b.subcw == nil) {
		# the items' min-content contributions with the rows sized:
		# where one changes, the columns are sized again, once, and
		# the rows after them (Grid 2 §11.1 step 3;
		# grid-item-inline-contribution-002)
		rp := trackpos(rows, rowgap, -1, Style->ALstart);
		sec: list of (ref Box, int, int);
		changed := 0;
		for(i = 0; i < len items; i++) {
			g := items[i];
			k := g.box;
			if(g.empty || issubgrid(k, 0) || issubgrid(k, 1) || !intrinsiccol(cols, g.c0, g.c1) || g.r0 < 0 || g.r1 > len rows)
				continue;
			ah := trackend(rows, rp, g.r1 - 1, rowgap) - rp[g.r0];
			(h, v) := secondh(b, k, ah);
			(sizerows, sizerowsh, sizerowsgap) = (rows, ch, rowgap);
			ra := rowarea(g.r0, g.r1);
			sizerows = nil;
			kp := pcth;
			pcth = ra;
			(omn, nil) := contribution(k);
			pcth = h;
			if(v >= 0) {
				pcthbox = k;
				pcthval = v;
			}
			(nmn, nil) := contribution(k);
			pcthbox = nil;
			pcth = kp;
			if(nmn != omn)
				changed = 1;
			sec = (k, h, v) :: sec;
		}
		if(changed) {
			oseconds := seconds;
			seconds = sec;
			(sizerows, sizerowsh, sizerowsgap) = (rows, ch, rowgap);
			for(i = 0; i < len items; i++)
				items[i].extra += cshim[i];
			sizetracks(cols, colsizing, 1, cw, colgap, b);
			for(i = 0; i < len items; i++)
				items[i].extra -= cshim[i];
			sizerows = nil;
			seconds = oseconds;
			cpos = trackpos(cols, colgap, cw, st.justifycontent);
			for(i = 0; i < len items; i++) {
				g := items[i];
				k := g.box;
				if(issubgrid(k, 1))
					continue;
				aw := areaw(cols, cpos, g.c0, g.c1, colgap);
				sec2 := seconds;
				seconds = sec;
				(h, nil) := secondfor(k);
				seconds = sec2;
				kp := pcth;
				if(h >= 0)
					pcth = h;
				k.w = gridw(k, aw, b);
				pcth = kp;
				layblock(l, k, aw, -1, nil, 0, 0);
			}
			for(i = 0; i < len rowsizing; i++)
				rowsizing[i].extra += shim[i];
			sizetracks(rows, rowsizing, 0, ch, rowgap, b);
			for(i = 0; i < len rowsizing; i++)
				rowsizing[i].extra -= shim[i];
			ghr = 0.0;
			for(i = 0; i < len rows; i++)
				ghr += rows[i].base;
			gh = ir(ghr) + rowgap * ngaps(rows);
		}
	}
	if(ch < 0 && b.subrh == nil && st.rowgap.kind != Style->Lnormal && res(st.rowgap, 0) != res(st.rowgap, 1000)) {
		# a percentage row gap in a height its content decides: none
		# while that is found, then resolved against it, the height
		# kept (Grid 2 §10.1, Align 3 §8.1; grid-gutters-009)
		# its min-height and max-height applied (grid-gutters-016)
		rowgap = res(st.rowgap, clamph(b, gh + vextra(b), cbh) - vextra(b));
	}
	avh := ch;
	if(avh < 0)
		avh = gh;
	rpos := trackpos(rows, rowgap, avh, st.aligncontent);
	for(i = 0; i < len items; i++) {
		g := items[i];
		k := g.box;
		if(issubgrid(k, 0)) {
			k.subrh = subtracks(tracksizes(rows, g.r0, g.r1), k.mt + k.bt + k.pt, k.mb + k.bb + k.pb);
			k.subrnames = mergenames(rownames, g.r0, g.r1, sublisting(k.st.gridrows, g.r1 - g.r0 + 1));
			k.subrgap = rowgap;
		}
	}

	# a column as wide as its item's text rounded is that much wider or
	# narrower in fact: the items after it where they would then be,
	# to the fraction (a table's cfrac)
	gcf := array[len cols + 1] of {* => 0.0};
	if(!st.dirrtl) {
		for(i = 0; i < len items; i++) {
			g := items[i];
			k := g.box;
			if(g.c1 == g.c0 + 1 && gcf[g.c0 + 1] == 0.0 && k.ml + k.w + k.mr == areaw(cols, cpos, g.c0, g.c1, colgap))
				gcf[g.c0 + 1] = boxfrac(k);
		}
		for(i = 1; i <= len cols; i++)
			gcf[i] += gcf[i-1];
	}
	(bside, bshim) := colbaseshims(items, len cols, st, 0, smx, sown);
	# the grid's own first baseline: an item of its first row aligned
	# by baselines, else the first of that row in row-major order
	# (Grid 2 §10.1; grid-baseline-001)
	b.gbase = nil;
	if(!st.xposed) {
		r0 := -1;
		for(i = 0; i < len items; i++)
			if(!items[i].empty && (r0 < 0 || items[i].r0 < r0))
				r0 = items[i].r0;
		bi, fi: ref Gi;
		for(i = 0; i < len items; i++) {
			g := items[i];
			if(g.empty || g.r0 != r0)
				continue;
			if(gridbaseline(g, st) == 1 && (bi == nil || g.c0 < bi.c0))
				bi = g;
			if(fi == nil || g.c0 < fi.c0)
				fi = g;
		}
		if(bi == nil)
			bi = fi;
		if(bi != nil)
			b.gbase = bi.box;
	}
	# place each item in its area, aligned
	for(i = 0; i < len items; i++) {
		g := items[i];
		k := g.box;
		ks := k.st;
		ax := cpos[g.c0];
		aw := areaw(cols, cpos, g.c0, g.c1, colgap);
		ay := rpos[g.r0];
		ah := trackend(rows, rpos, g.r1 - 1, rowgap) - ay;
		js := ks.justifyself;
		if(js == Style->ALauto)
			js = st.justifyitems;
		as := ks.alignself;
		if(as == Style->ALauto)
			as = st.alignitems;
		if(isrange(k)) {
			# a slider has no ratio: normal stretches it, as it does
			# what is not replaced (grid-self-alignment-stretch-input-range)
			if(as == Style->ALnormal)
				as = Style->ALstretch;
			if(js == Style->ALnormal)
				js = Style->ALstretch;
		}
		if(issubgrid(k, 0)) {
			# its height is its tracks', whatever its properties say (§9.3)
			imposeh(l, k, ah - k.mt - k.mb, aw, ah);
		} else if(k.kind == Kreplaced && !checkable(k) && k.orth == nil && ks.width.kind == Style->Lauto && ks.height.kind == Style->Lauto &&
		   (as == Style->ALstretch && ks.mt.kind != Style->Lauto && ks.mb.kind != Style->Lauto ||
		    js == Style->ALstretch && ks.ml.kind != Style->Lauto && ks.mr.kind != Style->Lauto)) {
			# a replaced item stretched in one axis keeps its ratio in
			# the other; in both it fills its area (csswg-drafts#5713;
			# replaced-alignment-with-aspect-ratio-*)
			(rw, rh) := replacedsize(k, aw, ah);
			sv := as == Style->ALstretch && ks.mt.kind != Style->Lauto && ks.mb.kind != Style->Lauto;
			sh := js == Style->ALstretch && ks.ml.kind != Style->Lauto && ks.mr.kind != Style->Lauto;
			w := rw;
			h := rh;
			if(sv)
				h = ah - k.mt - k.mb - vextra(k);
			if(sh)
				w = aw - k.ml - k.mr - hextra(k);
			# (through its ratio: with none, the other size is its own;
			# grid-item-no-aspect-ratio-stretch-1)
			(iw, ih) := natsize(k);
			ratio := aspect(k, iw, ih);
			if(sv && !sh && ratio > 0.0) {
				if(rh > 0 && rw > 0)
					w = ir(real h * real rw / real rh);
				else
					w = ir(real h * ratio);	# a natural size of 0 by 20 (grid-item-aspect-ratio-stretch-3)
			}
			if(sh && !sv && ratio > 0.0) {
				if(rh > 0 && rw > 0)
					h = ir(real w * real rh / real rw);
				else
					h = ir(real w / ratio);
			}
			# no smaller than its automatic minimum, its natural size (§6.6;
			# column-item-minmax-img-002-ref, a track of minmax(auto, 0))
			# (only where it spans a track of auto minimum: in fixed
			# ones, a range input stretched to rows of 0 is 0 tall;
			# grid-self-alignment-stretch-input-range)
			# (where the tracks of both axes have fixed maximums the
			# minimum is clamped to them, its transfer from the other
			# axis too: grid-item-minmax-img-002)
			bothfixed := autofixed(cols, g.c0, g.c1) && autofixed(rows, g.r0, g.r1);
			if(ks.minwidth.kind == Style->Lauto && w < rw && anyautolo(cols, g.c0, g.c1) && !bothfixed)
				w = rw;
			if(ks.minheight.kind == Style->Lauto && h < rh && anyautolo(rows, g.r0, g.r1) && !bothfixed)
				h = rh;
			k.w = clampw(k, w + hextra(k), aw);
			k.h = clamph(k, h + vextra(k), ah);
		} else if((as == Style->ALnormal && !(ks.aspect > 0.0) || as == Style->ALstretch) && ks.height.kind == Style->Lauto &&
		   ks.mt.kind != Style->Lauto && ks.mb.kind != Style->Lauto && (k.kind != Kreplaced || checkable(k) || k.orth != nil)) {
			# (normal is start for an item with a ratio, Grid 2 §6.2; grid-aspect-ratio-007;
			# a checkbox or radio stretches, an image or a text field does not:
			# stretch-grid-item-checkbox-input, -text-input-overflow)
			sth := clamph(k, ah - k.mt - k.mb, ah);
			if(as == Style->ALstretch && ks.aspect > 0.0 && k.kind != Kreplaced && js == Style->ALnormal && ks.width.kind == Style->Lauto &&
			   (rw := ratiow(k, sth)) >= 0)
				k.w = clampw(k, rw, aw);	# its width from the height it is stretched to (grid-aspect-ratio-028)
			if(k.orth != nil) {
				# its width what its lines take across that height,
				# where the columns were sized without it (fixed
				# ones: row-explicit-placement-007-ref)
				if(ks.width.kind == Style->Lauto || sizekw(ks.width) || ks.width.kind == Style->Lfit) {
					kp := pcth;
					pcth = ah;
					k.w = gridw(k, aw, b);
					pcth = kp;
				}
				k.h = sth;	# (its content laid out across at that size once all is placed: orthfinal)
			} else
				imposeh(l, k, sth, aw, ah);
		} else if(ks.height.pct != 0.0 || ks.minheight.pct != 0.0 || ks.maxheight.pct != 0.0 || heightmatters(k)) {
			# the area's height is definite for it (Grid 2 §6.6); a
			# replaced item of auto width takes its width from the
			# height that gives it, through its ratio (an svg logo at
			# height: 100%, width: auto: bbc.com/news)
			if(k.kind == Kreplaced && ks.width.kind == Style->Lauto) {
				(rw, nil) := replacedsize(k, aw, ah);
				k.w = rw + hextra(k);
			}
			layblock(l, k, aw, ah, nil, 0, 0);
		}
		x := ax + k.ml + crossoff(js, aw, k.w + k.ml + k.mr);
		if(bside[i] == 1)
			x = ax + k.ml + bshim[i];
		else if(bside[i] == 2)
			x = ax + aw - k.mr - k.w - bshim[i];
		if(ks.ml.kind == Style->Lauto && ks.mr.kind == Style->Lauto)
			x = ax + max(0, (aw - k.w)/2);	# (auto margins are never negative: an item larger than its area is at its start, grid-item-auto-margins-001)
		if(st.dirrtl && (!issubgrid(b, 1) || b.subcrev) && !islanes(b)) {
			# the columns run from the right (Grid 2 §7.1): the area
			# is mirrored, start being its right edge; left and right
			# stay physical (a subgrid's tracks are its parent's, in
			# the parent's order; grid lanes mirror their own)
			x = cw - ax - aw + k.ml + (aw - k.w - k.ml - k.mr) - crossoff(js, aw, k.w + k.ml + k.mr);
			if(js == Style->ALleft || js == Style->ALright)
				x = cw - ax - aw + k.ml + crossoff(js, aw, k.w + k.ml + k.mr);
			if(ks.ml.kind == Style->Lauto && ks.mr.kind == Style->Lauto)
				x = cw - ax - aw + (aw - k.w) - max(0, (aw - k.w)/2);
			# a baseline group's side is physical: the mirrored area's
			# left or right edge (grid-justify-baseline-001)
			if(bside[i] == 1)
				x = cw - ax - aw + k.ml + bshim[i];
			else if(bside[i] == 2)
				x = cw - ax - k.mr - k.w - bshim[i];
		}
		# at its area's end: its text from its unrounded width there, as
		# a right float's
		pf := 0.0;
		if(g.c0 < len gcf)
			pf = gcf[g.c0];
		if(!st.dirrtl && !(ks.ml.kind == Style->Lauto && ks.mr.kind == Style->Lauto) &&
		   (e := aw - k.w - k.ml - k.mr) > 0 && crossoff(js, aw, k.w + k.ml + k.mr) == e && g.c1 < len gcf)
			pf = gcf[g.c1] - boxfrac(k);	# from its area's end unrounded
		x += ir(pf);
		k.pfx = pf - real ir(pf);
		y := ay + k.mt + crossoff(as, ah, k.h + k.mt + k.mb);
		if(ks.mt.kind == Style->Lauto && ks.mb.kind == Style->Lauto)
			y = ay + max(0, (ah - k.h)/2);
		else if(ks.mt.kind == Style->Lauto)
			y = ay + max(0, ah - k.mb - k.h);	# the auto margin takes the space, before any alignment (Grid 2 §11.2; grid-baseline-001)
		else if(ks.mb.kind == Style->Lauto)
			y = ay + k.mt;
		else if(((pbk, psh) := pshimof(opshims, k)).t0 != 0) {
			# a subgrid's item in its parent's group
			if(pbk == 1)
				y = ay + psh + k.mt;
			else
				y = ay + ah - psh - k.mb - k.h;
		} else if((bk := gridbaseline(g, st)) != 0 && g.r0 >= 0 && g.r1 <= len rows && nbase[r := gbrow(g, bk)] > 0) {
			if(bk == 1)
				y = ay + rbase[r] - itembase(k) + k.mt;
			else	# at the area's end, or its start if the group is too tall (safe)
				y = ay + max(ah - rbase[r], rabove[r/2] * (g.r1 == g.r0 + 1)) + itemlastbase(k) - k.mb - k.h;
		}
		k.x = b.bl + b.pl + x;
		k.y = b.bt + b.pt + y;
		relative(k, aw, ah);
	}
	pshims = opshims;
	h := sh;
	if(h < 0) {
		h = gh + vextra(b);
		if((c := containh(b)) >= 0)
			h = c;
		if((fill := quirkfill(l, b, cbh)) > h)
			h = fill;
	}
	hauto := gh + vextra(b);
	if(ratfloor && h < hauto)
		h = hauto;
	if(kwsize(b.st.maxheight) && h > hauto)
		h = hauto;	# a keyword block size is the content's (block-size-with-min-or-max-content-3)
	b.h = clamph(b, h, cbh);
	if(kwsize(b.st.minheight) && b.h < hauto)
		b.h = hauto;
	(gridleadc, gridleadr) = (leadc, leadr);
	gridabs(l, b, cols, cpos, colgap, xcnames, ncexp, rows, rpos, rowgap, xrnames, nrexp, ars);
	(gridleadc, gridleadr) = (0, 0);
	gridrecord(b, cols, ocnames, rows, ornames, lastend(cols, cpos, colgap), lastend(rows, rpos, rowgap));
}

# A grid's tracks as last laid out, for the resolved value of
# grid-template-columns and -rows (Grid 2 §7.2.6): each track's used
# size and its lines' names, the grid's own
Gridrec: adt {
	box:	ref Box;
	cw, rh:	array of real;
	cn, rn:	array of list of string;
	cend, rend:	int;	# where its last column and row end, in its content box
};
gridrecs: list of ref Gridrec;

gridrecord(b: ref Box, cols: array of ref Track, cn: array of list of string, rows: array of ref Track, rn: array of list of string, cend, rend: int)
{
	cw := array[len cols] of real;
	for(i := 0; i < len cols; i++)
		cw[i] = cols[i].base;
	rh := array[len rows] of real;
	for(i = 0; i < len rows; i++)
		rh[i] = rows[i].base;
	for(l := gridrecs; l != nil; l = tl l)
		if((hd l).box == b) {
			(hd l).cw = cw;
			(hd l).rh = rh;
			(hd l).cn = cn;
			(hd l).rn = rn;
			(hd l).cend = cend;
			(hd l).rend = rend;
			return;
		}
	gridrecs = ref Gridrec(b, cw, rh, cn, rn, cend, rend) :: gridrecs;
}

# the resolved value of b's grid-template-columns (cols) or -rows, in
# CSS pixels at dpr device pixels each: nil when b is no grid laid out
gridlisting(b: ref Box, cols: int, dpr: real): string
{
	if(b == nil)
		return nil;
	# a subgrid lists the names of the lines it spans, its own (§9.1)
	sub := b.st.subrows;
	tr := b.subrh;
	v := b.st.gridrows;
	if(cols) {
		(sub, tr, v) = (b.st.subcols, b.subcw, b.st.gridcols);
	}
	if(sub && tr != nil) {
		names := sublisting(v, len tr + 1);
		r := "subgrid";
		for(i := 0; i < len names; i++)
			r += " " + namelist(names[i]);
		return r;
	}
	g: ref Gridrec;
	for(l := gridrecs; l != nil; l = tl l)
		if((hd l).box == b) {
			g = hd l;
			break;
		}
	if(g == nil)
		return nil;
	(sz, nm) := (g.rh, g.rn);
	if(cols)
		(sz, nm) = (g.cw, g.cn);
	if(len sz == 0)
		return "none";
	r := "";
	for(i := 0; i <= len sz; i++) {
		if(i < len nm && nm[i] != nil)
			r += namelist(nm[i]) + " ";
		if(i < len sz)
			r += pxstr(sz[i] / dpr) + " ";
	}
	return r[0:len r - 1];
}

namelist(l: list of string): string
{
	r := "[";
	for(; l != nil; l = tl l) {
		r += hd l;
		if(tl l != nil)
			r += " ";
	}
	return r + "]";
}

pxstr(v: real): string
{
	# to a thousandth, trailing zeros dropped
	neg := v < 0.0;
	if(neg)
		v = -v;
	m := big (v * 1000.0);	# a conversion rounds
	r := string (m / big 1000);
	f := int (m % big 1000);
	if(f != 0) {
		d := sys->sprint("%03d", f);
		while(d[len d - 1] == '0')
			d = d[0:len d - 1];
		r += "." + d;
	}
	if(neg && m != big 0)
		r = "-" + r;
	return r + "px";
}

# a subgrid's own line-name lists for n lines: those given after the
# keyword, a repeat(auto-fill, ...) taking the lines the others leave
# (as many whole repeats as fit), the whole cut to n (Grid 2 §9.1)
sublisting(v: array of ref Tok, n: int): array of list of string
{
	before, after, rep: list of list of string;
	(nbefore, nafter, nrep) := (0, 0, 0);
	seen := 0;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Css->Kblock && t.s == "[") {
			if(seen) {
				after = blocknames(t) :: after;
				nafter++;
			} else {
				before = blocknames(t) :: before;
				nbefore++;
			}
		} else if(t.kind == Css->Kfunction && t.s == "repeat") {
			(cnt, auto, lists, nl) := repnames(t);
			if(auto && !seen) {
				seen = 1;
				rep = lists;
				nrep = nl;
			} else if(cnt > 0) {
				for(c := 0; c < cnt; c++)
					for(ll := lists; ll != nil; ll = tl ll) {
						if(seen) {
							after = hd ll :: after;
							nafter++;
						} else {
							before = hd ll :: before;
							nbefore++;
						}
					}
			}
		}
	}
	nr := 0;
	if(nrep > 0 && n - nbefore - nafter > 0)
		nr = (n - nbefore - nafter) / nrep;
	# the lists were gathered reversed: put them in order
	ord: list of list of string;
	l: list of list of string;
	for(l = revl(before); l != nil; l = tl l)
		ord = hd l :: ord;
	for(c := 0; c < nr; c++)
		for(l = rep; l != nil; l = tl l)	# repnames gives them in order
			ord = hd l :: ord;
	for(l = revl(after); l != nil; l = tl l)
		ord = hd l :: ord;
	ord = revl(ord);
	a := array[n] of list of string;
	k := 0;
	for(l = ord; l != nil && k < n; l = tl l)
		a[k++] = hd l;
	return a;	# lines with no names left: []
}

revl(l: list of list of string): list of list of string
{
	r: list of list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

blocknames(t: ref Tok): list of string
{
	names: list of string;
	for(k := len t.kids - 1; k >= 0; k--)
		if(t.kids[k].kind == Css->Kident)
			names = t.kids[k].s :: names;
	return names;
}

# repeat(count, [a] [b] ...) in a subgrid's listing: its count (0 for
# auto-fill), whether it is auto-fill, and its name lists in order
repnames(t: ref Tok): (int, int, list of list of string, int)
{
	cnt := 0;
	auto := 0;
	lists: list of list of string;
	n := 0;
	for(k := 0; k < len t.kids; k++) {
		x := t.kids[k];
		if(x.kind == Css->Kident && x.s == "auto-fill")
			auto = 1;
		else if(x.kind == Css->Knumber && cnt == 0)
			cnt = int x.n;
		else if(x.kind == Css->Kblock && x.s == "[") {
			lists = blocknames(x) :: lists;
			n++;
		}
	}
	return (cnt, auto, revl(lists), n);
}

# Place a grid container's items (Grid 2 §8.5): definite in both
# axes, then those definite in the axis items flow along, then the
# rest, sparsely or densely.  The children are first put in
# order-modified document order, which is the painting order too
# (§10.1); absolutely positioned children are not items and keep their
# places.  Returns the items and the implicit grid's size.
gridplace(b: ref Box, lencols, lenrows: int, colnames, rownames: array of list of string, ars: list of (string, int, int, int, int)): (array of ref Gi, int, int)
{
	st := b.st;
	clampc := b.subcw != nil;	# a subgrid has no implicit grid: lines past its own are clamped (§9.4)
	clampr := b.subrh != nil;
	# a subgrid's areas lie within it, cut at its edges (§9.5); and an
	# area's edges are lines named name-start and name-end (§7.3.2)
	if(ars != nil) {
		na: list of (string, int, int, int, int);
		for(a := ars; a != nil; a = tl a) {
			(an, r0, r1, c0, c1) := hd a;
			if(clampc) {
				c0 = min(c0, lencols);
				c1 = min(c1, lencols);
			}
			if(clampr) {
				r0 = min(r0, lenrows);
				r1 = min(r1, lenrows);
			}
			na = (an, r0, r1, c0, c1) :: na;
		}
		ars = na;
		colnames = areanames(colnames, ars, 1);
		rownames = areanames(rownames, ars, 0);
	}
	ncols := lencols;
	if(ncols == 0)
		ncols = 1;
	nrows := lenrows;
	if(nrows == 0)
		nrows = 1;
	# the children in order-modified document order, which is the
	# painting order too (Grid 2 §10.1); absolutely positioned
	# children are not items and keep their places
	for(oi := 1; oi < len b.kids; oi++)
		for(om := oi; om > 0 && orderof(b.kids[om]) < orderof(b.kids[om-1]); om--)
			(b.kids[om], b.kids[om-1]) = (b.kids[om-1], b.kids[om]);

	# placement
	gi: list of ref Gi;
	(leadc, leadr) := (0, 0);
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k))
			continue;	# placed once the tracks are: gridabs
		ks := k.st;
		g := ref Gi(k, -1, -1, -1, -1, 0, 0, 0, 0);
		if(ks.gridarea != nil) {
			for(a := ars; a != nil; a = tl a) {
				(an, r0, r1, c0, c1) := hd a;
				if(an == ks.gridarea) {
					(g.r0, g.r1, g.c0, g.c1) = (r0, r1, c0, c1);
					break;
				}
			}
		}
		if(g.r0 < 0) {
			gridraw = wantlead && !clampc;
			(g.c0, g.c1) = gridspan(ks.colstart, ks.colend, colnames, lencols, ars, 1);
			gridraw = wantlead && !clampr;
			(g.r0, g.r1) = gridspan(ks.rowstart, ks.rowend, rownames, lenrows, ars, 0);
			gridraw = 0;
			if(wantlead && !clampc && g.c0 != AUTO && g.c0 < leadc)
				leadc = g.c0;
			if(wantlead && !clampr && g.r0 != AUTO && g.r0 < leadr)
				leadr = g.r0;
		}
		if(clampc && g.c0 >= 0)
			(g.c0, g.c1) = clamplines(g.c0, g.c1, lencols);
		if(clampr && g.r0 >= 0)
			(g.r0, g.r1) = clamplines(g.r0, g.r1, lenrows);
		gi = g :: gi;
	}
	# implicit tracks before the explicit grid for lines before it:
	# every definite line moves past them (§8.3, §7.5;
	# grid-auto-fit-implicit-and-spanning-001)
	(leadc, leadr) = (-leadc, -leadr);
	if(leadc > MAXTRACKS)
		leadc = MAXTRACKS;
	if(leadr > MAXTRACKS)
		leadr = MAXTRACKS;
	for(gl := gi; gl != nil; gl = tl gl) {
		g := hd gl;
		if(g.c0 == AUTO)
			(g.c0, g.c1) = (-1, -1);
		else if(g.c0 != -1 || g.c1 != -1)
			(g.c0, g.c1) = (g.c0 + leadc, g.c1 + leadc);
		if(g.r0 == AUTO)
			(g.r0, g.r1) = (-1, -1);
		else if(g.r0 != -1 || g.r1 != -1)
			(g.r0, g.r1) = (g.r0 + leadr, g.r1 + leadr);
	}
	ncols += leadc;
	nrows += leadr;
	(gridleadc, gridleadr) = (leadc, leadr);
	items := array[len gi] of ref Gi;
	for(i = len items - 1; i >= 0; i--) {
		items[i] = hd gi;
		gi = tl gi;
	}
	colflow := st.autoflow & 1;
	dense := st.autoflow & 2;
	# The implicit grid grows to hold definite placements, and, in the
	# axis items flow across, the largest span of an item placed
	# automatically in it (§8.5 step 1): otherwise it could never fit.
	for(i = 0; i < len items; i++) {
		g := items[i];
		if(g.c1 > ncols)
			ncols = g.c1;
		if(g.r1 > nrows)
			nrows = g.r1;
		if(!colflow && g.c0 < 0) {
			cs := spanof(g.c0, g.c1, g.box.st.colstart, g.box.st.colend);
			if(cs > ncols)
				ncols = cs;
		}
		if(colflow && g.r0 < 0) {
			rs := spanof(g.r0, g.r1, g.box.st.rowstart, g.box.st.rowend);
			if(rs > nrows)
				nrows = rs;
		}
	}
	occ := ref Occ(array[0] of array of byte, ncols);
	# 1: definite in both
	for(i = 0; i < len items; i++) {
		g := items[i];
		if(g.r0 >= 0 && g.c0 >= 0)
			occ.mark(g.r0, g.r1, g.c0, g.c1);
	}
	# definite in the axis items flow along only: the first free cells
	# in that row (or column), past what this step put there (§8.5 step 1)
	rcur := array[nrows] of {* => 0};
	ccur := array[ncols] of {* => 0};
	for(i = 0; i < len items; i++) {
		g := items[i];
		ks := g.box.st;
		if(!colflow && g.r0 >= 0 && g.c0 < 0) {
			cs := spanof(g.c0, g.c1, ks.colstart, ks.colend);
			c := rcur[g.r0];
			while(!occ.free(g.r0, g.r1, c, c + cs))
				c++;
			g.c0 = c;
			g.c1 = c + cs;
			rcur[g.r0] = g.c1;
			if(g.c1 > ncols)
				ncols = g.c1;
			occ.mark(g.r0, g.r1, g.c0, g.c1);
		} else if(colflow && g.c0 >= 0 && g.r0 < 0) {
			rs := spanof(g.r0, g.r1, ks.rowstart, ks.rowend);
			r := ccur[g.c0];
			while(!occ.free(r, r + rs, g.c0, g.c1))
				r++;
			g.r0 = r;
			g.r1 = r + rs;
			ccur[g.c0] = g.r1;
			if(g.r1 > nrows)
				nrows = g.r1;
			occ.mark(g.r0, g.r1, g.c0, g.c1);
		}
	}
	# 2: definite in one axis, then 3: fully automatic
	cr := 0;
	cc := 0;
	for(i = 0; i < len items; i++) {
		g := items[i];
		if(g.r0 >= 0 && g.c0 >= 0)
			continue;
		rs := spanof(g.r0, g.r1, items[i].box.st.rowstart, items[i].box.st.rowend);
		cs := spanof(g.c0, g.c1, items[i].box.st.colstart, items[i].box.st.colend);
		if(cs > ncols && !colflow)
			cs = ncols;
		if(rs > nrows && colflow)
			rs = nrows;
		if(colflow) {
			# column-major: transpose the search
			if(g.c0 < 0) {
				c := cc;
				r := cr;
				if(dense) {
					c = 0;
					r = 0;
				}
				for(;; ) {
					if(g.r0 >= 0)
						r = g.r0;
					if(r + rs > nrows && g.r0 < 0) {
						r = 0;
						c++;
						continue;
					}
					if(occ.free(r, r + rs, c, c + cs))
						break;
					r++;
					if(g.r0 >= 0) {
						c++;
						r = g.r0;
					}
				}
				g.c0 = c;
				g.c1 = c + cs;
				if(g.r0 < 0) {
					g.r0 = r;
					g.r1 = r + rs;
				}
				cc = g.c0;
				cr = g.r1;
			}
		} else {
			if(g.r0 < 0) {
				r := cr;
				c := cc;
				if(dense) {
					r = 0;
					c = 0;
				} else if(g.c0 >= 0 && g.c0 < cc)
					r++;	# a definite column before the cursor: the next row (§8.5 step 3)
				for(;;) {
					if(g.c0 >= 0)
						c = g.c0;
					if(c + cs > ncols) {
						c = 0;
						r++;
						continue;
					}
					if(occ.free(r, r + rs, c, c + cs))
						break;
					if(g.c0 >= 0) {
						r++;
						continue;
					}
					c++;
				}
				if(g.c0 < 0) {
					g.c0 = c;
					g.c1 = c + cs;
				}
				g.r0 = r;
				g.r1 = r + rs;
				cr = g.r0;
				cc = g.c1;
			}
		}
		if(g.c1 > ncols)
			ncols = g.c1;
		occ.mark(g.r0, g.r1, g.c0, g.c1);
	}
	nrows = lenrows;
	for(i = 0; i < len items; i++) {
		# every item spans at least one track: a negative index later
		# is a crash under the JIT
		g := items[i];
		if(g.c0 < 0)
			g.c0 = 0;
		if(g.r0 < 0)
			g.r0 = 0;
		if(g.c1 <= g.c0)
			g.c1 = g.c0 + 1;
		if(g.r1 <= g.r0)
			g.r1 = g.r0 + 1;
		if(g.r1 > nrows)
			nrows = g.r1;
		if(g.c1 > ncols)
			ncols = g.c1;
	}
	return (items, ncols, nrows);
}

clamplines(a0, a1, n: int): (int, int)
{
	if(n < 1)
		n = 1;
	if(a1 > n)
		a1 = n;
	if(a0 >= a1)
		a0 = a1 - 1;
	if(a0 < 0)
		a0 = 0;
	if(a1 <= a0)
		a1 = a0 + 1;
	return (a0, a1);
}

# a subgrid is stretched in its subgridded axes: its own sizes and
# self-alignment there are ignored (Grid 2 §9; subgrid-stretch)
subgridstretch(b, k: ref Box)
{
	if(k.st == nil || k.st.xposed || b.st == nil)
		return;
	(r, c) := (issubgrid(k, 0), issubgrid(k, 1));
	auto := Style->Len(Style->Lauto, 0.0, 0.0, nil);
	if((in := k.orth) != nil && in.kind == Kgrid && in.st != nil && !isabs(k) && !(in.st.contain & (Style->CTlayout | Style->CTpaint)) && in.st.cqtype == 0) {
		# an orthogonal subgrid: its rows are its parent's columns,
		# its columns the rows; its inner box laid out across
		(r, c) = (in.st.subcols, in.st.subrows);
		if(r || c) {
			is := ref *in.st;
			none := Style->Len(Style->Lnone, 0.0, 0.0, nil);
			# (laid out across, its width is the element's height)
			(hr, wc) := (r, c);
			if(is.xposed)
				(hr, wc) = (c, r);
			if(hr)
				(is.height, is.minheight, is.maxheight) = (auto, auto, none);
			if(wc)
				(is.width, is.minwidth, is.maxwidth) = (auto, auto, none);
			in.st = is;
		}
	}
	if(islanes(b)) {
		# lanes subgrid only their grid axis (Grid 3 §6)
		if(lanesdown(b))
			r = 0;
		else
			c = 0;
	}
	if(!r && !c)
		return;
	st := ref *k.st;
	none := Style->Len(Style->Lnone, 0.0, 0.0, nil);
	# rows run in the block axis: a vertical element's width
	(hr, wc) := (r, c);
	if(k.orth == nil && vert(st.wmode))
		(hr, wc) = (c, r);
	if(hr)
		(st.height, st.minheight, st.maxheight) = (auto, auto, none);
	if(wc)
		(st.width, st.minwidth, st.maxwidth) = (auto, auto, none);
	if(r)
		st.alignself = Style->ALstretch;
	if(c)
		st.justifyself = Style->ALstretch;
	k.st = st;
}

# whether k is a subgrid in an axis: its tracks there are its parent's
issubgrid(k: ref Box, cols: int): int
{
	if(k.kind != Kgrid)
		return 0;
	if(islanes(k) && lanesdown(k) != cols)
		return 0;	# lanes are a subgrid's only in their grid axis (Grid 3 §6)
	# a grid made an independent formatting context otherwise is no
	# subgrid (Grid 2 §9.1): layout or paint containment, a query
	# container (layout containment), out of flow
	ks := k.st;
	if(ks.contain & (Style->CTlayout | Style->CTpaint) || ks.cqtype != 0 || isabs(k))
		return 0;
	if(cols)
		return ks.subcols;
	return ks.subrows;
}

fixedtracks(a: array of int): array of ref Track
{
	t := array[len a] of ref Track;
	for(i := 0; i < len a; i++)
		t[i] = ref Track(Tsz(Tfixed, real a[i]), Tsz(Tfixed, real a[i]), 0.0, 0.0, 0, 0, 0);
	return t;
}

# the tracks a subgrid spans, as its own: its margin, border and
# padding at either edge come out of the first and last (§9.5), so
# that its lines stay its parent's
subtracks(a: array of int, lead, trail: int): array of int
{
	if(len a == 0)
		return a;
	# an edge more than its track fills takes from the next: the lines
	# stay where the parent's are, within the content box (abs-pos-002)
	if(lead < 0) {	# (a negative margin: the edge track grows)
		a[0] -= lead;
		lead = 0;
	}
	if(trail < 0) {
		a[len a - 1] -= trail;
		trail = 0;
	}
	for(i := 0; i < len a && lead > 0; i++) {
		d := min(lead, a[i]);
		a[i] -= d;
		lead -= d;
	}
	for(i = len a - 1; i >= 0 && trail > 0; i--) {
		d := min(trail, a[i]);
		a[i] -= d;
		trail -= d;
	}
	return a;
}

revints(a: array of int): array of int
{
	b := array[len a] of int;
	for(i := 0; i < len a; i++)
		b[i] = a[len a - 1 - i];
	return b;
}

# the first n names reversed (none for those past a's end)
revnames(a: array of list of string, n: int): array of list of string
{
	b := array[n] of list of string;
	for(i := 0; i < n; i++)
		if(n - 1 - i < len a)
			b[i] = a[n - 1 - i];
	return b;
}

copyints(a: array of int): array of int
{
	b := array[len a] of int;
	b[0:] = a;
	return b;
}

# a subgrid's gutters widened by d (narrowed if negative): the tracks
# either side of each give up half of it, so the lines stay put
regap(a: array of int, d: int)
{
	# (a track may go negative: its lines are still its parent's, the
	# gutters overlapping it; grid-gap-011)
	for(i := 0; i + 1 < len a; i++) {
		a[i] -= d - d/2;
		a[i+1] -= d/2;
	}
}

tracksizes(t: array of ref Track, a0, a1: int): array of int
{
	if(a1 > len t)
		a1 = len t;
	if(a0 > a1)
		a0 = a1;
	# the positions rounded, not each size: three tracks of 50/3
	# are 17 16 17, ending at 50 (subgrid auto-track-sizing-004)
	a := array[a1 - a0] of int;
	cum := 0.0;
	for(i := a0; i < a1; i++) {
		p := ir(cum);
		cum += t[i].base;
		a[i - a0] = ir(cum) - p;
	}
	return a;
}

mergenames(parent: array of list of string, a0, a1: int, own: array of list of string): array of list of string
{
	n := a1 - a0 + 1;
	if(n < 1)
		n = 1;
	a := array[n] of list of string;
	for(i := 0; i < n; i++) {
		if(a0 + i < len parent)
			a[i] = parent[a0 + i];
		if(i < len own)
			for(l := own[i]; l != nil; l = tl l)
				a[i] = hd l :: a[i];
	}
	# an area the subgrid is partly in: its -start and -end names
	# outside are clipped to the subgrid's edges (Grid 2 §9.5)
	for(p := 0; p < len parent; p++)
		for(l := parent[p]; l != nil; l = tl l) {
			nm := hd l;
			if(p < a0 && endswith(nm, "-start")) {
				e := nm[0:len nm - 6] + "-end";
				if(namedafter(parent, e, a0 + 1) && !haslinename(a[0], nm))
					a[0] = nm :: a[0];
			} else if(p > a1 && endswith(nm, "-end")) {
				st := nm[0:len nm - 4] + "-start";
				if(namedbefore(parent, st, a1) && !haslinename(a[n-1], nm))
					a[n-1] = nm :: a[n-1];
			}
		}
	return a;
}

namedafter(names: array of list of string, nm: string, from: int): int
{
	for(i := from; i < len names; i++)
		if(haslinename(names[i], nm))
			return 1;
	return 0;
}

namedbefore(names: array of list of string, nm: string, upto: int): int
{
	for(i := 0; i < upto && i < len names; i++)
		if(haslinename(names[i], nm))
			return 1;
	return 0;
}

haslinename(l: list of string, nm: string): int
{
	for(; l != nil; l = tl l)
		if(hd l == nm)
			return 1;
	return 0;
}

endswith(s, t: string): int
{
	return len s > len t && s[len s - len t:] == t;
}

# the items that size an axis: a subgrid in it stands aside for its
# items, which take the lines it spans and, at its edges, its margin,
# border and padding (Grid 2 §9.5); so on down through nested subgrids
subgridded(items: array of ref Gi, cols, pgap: int): array of ref Gi
{
	l: list of ref Gi;
	n := 0;
	for(i := 0; i < len items; i++) {
		g := items[i];
		if(issubgrid(g.box, cols)) {
			for(sl := subitems(g.box, g, cols, pgap); sl != nil; sl = tl sl) {
				l = hd sl :: l;
				n++;
			}
		} else {
			l = g :: l;
			n++;
		}
	}
	a := array[n] of ref Gi;
	for(i = n - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	return a;
}

# a subgrid's own gap, if it gives one, replaces its parent's within
# it: the difference is half a margin on each item beside the gutter
# (Grid 2 §9.3); -1 when it gives none
subgap(k: ref Box, cols, pgap: int): int
{
	ks := k.st;
	if(cols) {
		if(ks.colgap.kind == Style->Lnormal)
			return -1;
		return res(ks.colgap, 0);
	}
	if(ks.rowgap.kind == Style->Lnormal)
		return -1;
	return res(ks.rowgap, 0);
}

pctgap(ks: ref St, cols: int): int
{
	g := ks.rowgap;
	if(cols)
		g = ks.colgap;
	return g.kind != Style->Lnormal && res(g, 0) != res(g, 1000);
}

# whether a grid's columns run from the right: a subgrid of grid lanes
# has their tracks in their physical order, from the left
effrtl(b: ref Box): int
{
	return b.st.dirrtl;
}

# whether a subgrid's columns run the other way to those of the grid
# its column tracks come from
subreversed(k: ref Box): int
{
	p := k.parent;
	while(p != nil && issubgrid(p, 1))
		p = p.parent;
	if(p == nil || islanes(k))
		return 0;
	return k.st.dirrtl != p.st.dirrtl;
}

subinh := -1;	# the gap of the subgrid subitems is inside, for one whose gap is normal
subitems(k: ref Box, g: ref Gi, cols, pgap: int): list of ref Gi
{
	ks := k.st;
	gd := 0;	# the gap difference items beside a gutter carry, half each
	gs := subgap(k, cols, pgap);
	if(gs < 0)
		gs = subinh;	# normal: the enclosing subgrid's
	if(gs >= 0)
		gd = gs - pgap;
	(kcols, kcn) := tracks(ks.gridcols, -1, 0);
	(krows, krn) := tracks(ks.gridrows, -1, 0);
	nc := len kcols;
	nr := len krows;
	if(ks.subcols)
		nc = g.c1 - g.c0;
	if(ks.subrows)
		nr = g.r1 - g.r0;
	# placed as a subgrid would place them (lines past its own clamped)
	ocw := k.subcw;
	orh := k.subrh;
	if(ks.subcols && ocw == nil)
		k.subcw = array[nc] of {* => 0};
	if(ks.subrows && orh == nil)
		k.subrh = array[nr] of {* => 0};
	(inner, nil, nil) := gridplace(k, nc, nr, kcn, krn, areas(ks.gridareas));
	k.subcw = ocw;
	k.subrh = orh;
	if(k.ml == 0 && k.mr == 0 && k.bl == 0 && k.pl == 0)
		edges(k, 0);
	span := nc;
	lead := k.ml + k.bl + k.pl;
	trail := k.mr + k.br + k.pr;
	if(!cols) {
		span = nr;
		lead = k.mt + k.bt + k.pt;
		trail = k.mb + k.bb + k.pb;
	}
	# its columns running the other way to the grid's: its first the
	# grid's last, its start edge its physical one (writing-directions-002)
	rev := cols && ks.subcols && subreversed(k);
	if(rev) {
		# lead and trail are the grid's low and high side: the left
		# under a grid of ltr, the right under one of rtl (it is ltr)
		lead = k.ml + k.bl + k.pl;
		trail = k.mr + k.br + k.pr;
		if(!ks.dirrtl)
			(lead, trail) = (trail, lead);
	}
	r: list of ref Gi;
	for(i := 0; i < len inner; i++) {
		ig := inner[i];
		v := ref Gi(ig.box, g.r0, g.r1, g.c0, g.c1, 0, 0, 0, 0);
		first := 0;
		last := 0;
		# its lines in both axes where it is subgridded in them,
		# so a nested subgrid places its own items in its own
		# tracks (subgrid-no-items-on-edges-002)
		if(ks.subcols && g.c0 >= 0) {
			v.c0 = g.c0 + ig.c0;
			v.c1 = g.c0 + ig.c1;
			if(v.c1 > g.c1)
				v.c1 = g.c1;
			if(rev) {
				v.c0 = g.c1 - min(ig.c1, g.c1 - g.c0);
				v.c1 = g.c1 - ig.c0;
			}
		}
		if(ks.subrows && g.r0 >= 0) {
			v.r0 = g.r0 + ig.r0;
			v.r1 = g.r0 + ig.r1;
			if(v.r1 > g.r1)
				v.r1 = g.r1;
		}
		if(cols) {
			if(ks.subcols) {
				first = ig.c0 == 0;
				last = ig.c1 >= span;
				if(rev)
					(first, last) = (last, first);
			}
		} else if(ks.subrows) {
			first = ig.r0 == 0;
			last = ig.r1 >= span;
		}
		if(first)
			v.extra += lead;
		else
			v.extra += gd - gd/2;
		if(last)
			v.extra += trail;
		else
			v.extra += gd/2;
		{	# (columns' too, for their baselines: colbaseshims)
			v.lead = v.extra - gd/2;
			v.trail = v.extra - (gd - gd/2);
			if(first)
				v.lead = lead;
			else
				v.lead = gd - gd/2;
			if(last)
				v.trail = trail;
			else
				v.trail = gd/2;
		}
		if(issubgrid(ig.box, cols)) {
			# its items beside its edges carry what this subgrid
			# puts there: its own edge, or half its gutter
			# (subgrid-no-items-on-edges-002); a gap of normal
			# is this subgrid's gap, not the outer grid's
			oinh := subinh;
			subinh = gs;
			sl := subitems(ig.box, v, cols, pgap);
			subinh = oinh;
			for(; sl != nil; sl = tl sl) {
				w := hd sl;
				if(cols && w.c0 == v.c0 || !cols && w.r0 == v.r0) {
					w.extra += v.lead;
					w.lead += v.lead;
				}
				if(cols && w.c1 == v.c1 || !cols && w.r1 == v.r1) {
					w.extra += v.trail;
					w.trail += v.trail;
				}
				r = w :: r;
			}
		} else
			r = v :: r;
	}
	# an edge with no item in its track still counts, as an empty item would
	seenfirst := 0;
	seenlast := 0;
	for(rl := r; rl != nil; rl = tl rl) {
		w := hd rl;
		if(cols && w.c0 == g.c0 || !cols && w.r0 == g.r0)
			seenfirst = 1;
		if(cols && w.c1 == g.c1 || !cols && w.r1 == g.r1)
			seenlast = 1;
	}
	if(!seenfirst && !seenlast && span == 1 && lead + trail > 0) {
		# one track, both edges in it: one empty item, both its edges
		e := ref Gi(k, g.r0, g.r1, g.c0, g.c1, lead + trail, 1, lead, trail);
		r = e :: r;
		(seenfirst, seenlast) = (1, 1);
	}
	if(!seenfirst && lead > 0) {
		e := ref Gi(k, g.r0, g.r0 + 1, g.c0, g.c0 + 1, lead, 1, 0, 0);
		if(!cols)
			(e.c0, e.c1) = (g.c0, g.c1);
		else
			(e.r0, e.r1) = (g.r0, g.r1);
		r = e :: r;
	}
	if(!seenlast && trail > 0) {
		e := ref Gi(k, g.r1 - 1, g.r1, g.c1 - 1, g.c1, trail, 1, 0, 0);
		if(!cols)
			(e.c0, e.c1) = (g.c0, g.c1);
		else
			(e.r0, e.r1) = (g.r0, g.r1);
		r = e :: r;
	}
	# its own gutters, wider, must fit in the tracks it spans with
	# its edges, whether or not items are beside them: as an empty
	# item spanning them (row-subgrid-grid-gap-014; an empty track
	# not made wider where the others have room, grid-gap-010)
	if(gd > 0 && span > 1 && (cols && ks.subcols || !cols && ks.subrows)) {
		e := ref Gi(k, g.r0, g.r1, g.c0, g.c1, lead + trail + (span - 1) * gd, 1, 0, 0);
		r = e :: r;
	}
	return r;
}

# An absolutely positioned child of a grid container: its static
# position is the padding box's start, and, when the container is its
# containing block, the lines it names bound that block (Grid 2 §9)
gridabs(l: ref L, b: ref Box, cols: array of ref Track, cpos: array of int, colgap: int, colnames: array of list of string, ncexp: int,
	rows: array of ref Track, rpos: array of int, rowgap: int, rownames: array of list of string, nrexp: int, ars: list of (string, int, int, int, int))
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(!isabs(k))
			continue;
		cb := cbof(l, k);
		if(cb == b && !b.orthcb)	# (an orthogonal shell's inner grid is positioned by the shell: its child's static position is the content box's, grid-abspos-staticpos-justify-self-vertWM-003)
			pend(l, ref Abs(k, cb, b, b.bl, b.bt, nil, 0, ref gridabsarea(b, k, cols, cpos, colgap, colnames, ncexp, rows, rpos, rowgap, rownames, nrexp, ars), nil, 0, 0, nil));
		else {
			# the static position is in the grid's content box, the
			# containing block elsewhere (grid-abspos-staticpos-align-items-center),
			# the area its lines name where they name one
			ga: ref Rect;
			if(cb != nil && !vert(b.st.wmode) && !vert(cb.st.wmode))
				ga = gridcbarea(b, gridabsarea(b, k, cols, cpos, colgap, colnames, ncexp, rows, rpos, rowgap, rownames, nrexp, ars));
			pend(l, ref Abs(k, cb, b, b.bl, b.bt, nil, 0, nil, nil, 3, 0, ga));
		}
	}
	# a descendant whose containing block is the grid takes its grid
	# area too (§9.1), its static position its own (descendant-static-position-001)
	for(pl := l.pending; pl != nil; pl = tl pl) {
		a := hd pl;
		if(a.cb != b || a.sparent == b || a.area != nil || a.icb != nil || a.flexsp != 0)
			continue;
		a.area = ref gridabsarea(b, a.box, cols, cpos, colgap, colnames, ncexp, rows, rpos, rowgap, rownames, nrexp, ars);
		a.flexsp = 4;
	}
}

# a grid area r whose edges with no line are the padding box's, those
# edges the content box's instead
gridcbarea(b: ref Box, r: Rect): ref Rect
{
	p := Rect((b.bl, b.bt), (b.w - b.br, b.h - b.bb));
	if(r.min.x == p.min.x)
		r.min.x += b.pl;
	if(r.max.x == p.max.x)
		r.max.x -= b.pr;
	if(r.min.y == p.min.y)
		r.min.y += b.pt;
	if(r.max.y == p.max.y)
		r.max.y -= b.pb;
	return ref r;
}
# the grid area that is the containing block of the absolutely
# positioned box k: each edge a line of the explicit grid, or else the
# padding edge (§9.1)
gridabsarea(b, k: ref Box, cols: array of ref Track, cpos: array of int, colgap: int, colnames: array of list of string, ncexp: int,
	rows: array of ref Track, rpos: array of int, rowgap: int, rownames: array of list of string, nrexp: int, ars: list of (string, int, int, int, int)): Rect
{
	r := Rect((b.bl, b.bt), (b.w - b.br, b.h - b.bb));
	(c0, c1) := abslines(k.st.colstart, k.st.colend, colnames, ncexp, ars, 1, gridleadc, len cols);
	if(b.st.dirrtl) {
		# the columns run from the right: the start line is the area's right edge
		cw := b.w - hextra(b);
		if(c0 >= 0)
			r.max.x = b.bl + b.pl + cw - gridlinestart(cols, cpos, c0, colgap);
		if(c1 >= 0)
			r.min.x = b.bl + b.pl + cw - gridlineend(cols, cpos, c1, colgap);
	} else {
		if(c0 >= 0)
			r.min.x = b.bl + b.pl + gridlinestart(cols, cpos, c0, colgap);
		if(c1 >= 0)
			r.max.x = b.bl + b.pl + gridlineend(cols, cpos, c1, colgap);
	}
	(r0, r1) := abslines(k.st.rowstart, k.st.rowend, rownames, nrexp, ars, 0, gridleadr, len rows);
	if(r0 >= 0)
		r.min.y = b.bt + b.pt + gridlinestart(rows, rpos, r0, rowgap);
	if(r1 >= 0)
		r.max.y = b.bt + b.pt + gridlineend(rows, rpos, r1, rowgap);
	# a subgrid's lines lie within its content box: an edge track
	# its padding more than fills is no wider than nothing
	# (abs-pos-002: 30px less 36 of padding and border)
	if(issubgrid(b, 1)) {
		(lo, hi) := (b.bl + b.pl, b.w - b.br - b.pr);
		(ce, cs) := (c1, c0);
		if(b.st.dirrtl)
			(ce, cs) = (c0, c1);	# (its end line the left edge: abs-pos-002)
		if(ce >= 0)
			r.max.x = clampi(r.max.x, lo, hi);
		if(cs >= 0)
			r.min.x = clampi(r.min.x, lo, hi);
	}
	if(issubgrid(b, 0)) {
		(lo, hi) := (b.bt + b.pt, b.h - b.bb - b.pb);
		if(r0 >= 0)
			r.min.y = clampi(r.min.y, lo, hi);
		if(r1 >= 0)
			r.max.y = clampi(r.max.y, lo, hi);
	}
	return r;
}

clampi(v, lo, hi: int): int
{
	if(v > hi)
		v = hi;
	if(v < lo)
		v = lo;
	return v;
}

# the lines an absolutely positioned child names in one axis, in the
# tracks as laid out (lead of them before the explicit grid's nexp, ntot
# in all): -1 for auto, and for a line outside the implicit grid, each of
# which is the padding edge (Grid 2 §9.1); a span counted from the line
# given on the other side; the two swapped if backwards, and one alone if
# equal (positioned-grid-items-negative-indices-003)
abslines(sg, eg: Style->Gline, names: array of list of string, nexp: int, ars: list of (string, int, int, int, int), cols, lead, ntot: int): (int, int)
{
	a := absline(sg, names, nexp, 0, ars, cols);
	e := absline(eg, names, nexp, 1, ars, cols);
	if(a != AUTO && e == AUTO && eg.span) {
		n := clampspan(eg.span);
		if(eg.name != nil) {
			gridraw = 1;
			e = namedspan(names, a, eg.name, n, 1, nexp);
			gridraw = 0;
		} else
			e = a + n;
	} else if(e != AUTO && a == AUTO && sg.span) {
		n := clampspan(sg.span);
		if(sg.name != nil) {
			gridraw = 1;
			a = namedspan(names, e, sg.name, n, -1, nexp);
			gridraw = 0;
		} else
			a = e - n;
	}
	if(a != AUTO) {
		a += lead;
		if(a < 0 || a > ntot)
			a = -1;
	} else
		a = -1;
	if(e != AUTO) {
		e += lead;
		if(e < 0 || e > ntot)
			e = -1;
	} else
		e = -1;
	if(a >= 0 && e >= 0 && e < a)
		(a, e) = (e, a);
	if(a >= 0 && a == e)
		e = -1;
	return (a, e);
}

# the line g names, in the explicit grid's numbering (negative before
# it), or AUTO
absline(g: Style->Gline, names: array of list of string, nexp, end: int, ars: list of (string, int, int, int, int), cols: int): int
{
	if(g.span || g.n == 0 && g.name == nil)
		return AUTO;
	gridraw = 1;
	i := lineof(g, names, nexp, end);
	gridraw = 0;
	if(i == AUTO)
		return AUTO;
	if(g.name != nil && g.n == 0 && !namedline(names, g.name, end))
		for(l := ars; l != nil; l = tl l) {
			(an, r0, r1, c0, c1) := hd l;
			if(an != g.name)
				continue;
			if(cols)
				i = c0;
			else
				i = r0;
			if(end) {
				i = r1;
				if(cols)
					i = c1;
			}
		}
	return i;
}

# whether a line is named name, or name-start (name-end at an end)
namedline(names: array of list of string, name: string, end: int): int
{
	suffix := "-start";
	if(end)
		suffix = "-end";
	for(i := 0; i < len names; i++)
		if(hasname(names[i], name, suffix))
			return 1;
	return 0;
}

# where line i is: the start of track i, or the end of the last track
gridlinestart(t: array of ref Track, pos: array of int, i, gap: int): int
{
	if(len t == 0)
		return 0;
	if(i < len t)
		return pos[i];
	return trackend(t, pos, len t - 1, gap);
}

# where line i is as an area's end: the end of track i-1
gridlineend(t: array of ref Track, pos: array of int, i, gap: int): int
{
	if(len t == 0)
		return 0;
	if(i <= 0)
		return pos[0];
	if(i > len t)
		i = len t;
	return trackend(t, pos, i - 1, gap);
}

# a box under size containment is as tall as its explicit intrinsic
# height, whatever is in it (Contain 2 §4, Sizing 4 §5.1); -1 if not
containh(b: ref Box): int
{
	if(!(b.st.contain & Style->CTsize))
		return -1;
	h := vextra(b);
	if(b.st.cish.kind == Style->Lpx)
		h += ir(b.st.cish.px);
	return h;
}

# ---- grid lanes (Grid 3) ----
#
# Tracks in one axis, as a grid has; in the other, the items stack one
# after another, each going into whichever lane is shortest.

islanes(b: ref Box): int
{
	return b.kind == Kgrid && (b.st.display == Style->Dgridlanes || b.st.display == Style->Dinlinegridlanes);
}

# the lanes run down (the tracks are columns) unless the direction says
# row, or says nothing and only rows are given
lanesdown(b: ref Box): int
{
	st := b.st;
	case st.lanesdir & 3 {
	1 =>	return 0;
	2 =>	return 1;
	}
	return st.gridcols != nil || st.gridrows == nil;
}

# an item's lines in the grid axis
glines(g: ref Gi, down: int): (int, int)
{
	if(down)
		return (g.c0, g.c1);
	return (g.r0, g.r1);
}

setlines(g: ref Gi, down, a0, a1: int)
{
	if(down)
		(g.c0, g.c1) = (a0, a1);
	else
		(g.r0, g.r1) = (a0, a1);
}

# room left in a lane behind an item that spans past it: an item may
# start at a and must end by e (leaving the gutter before the next)
Gap: adt {
	a, e:	int;
	prev:	int;	# the item before it, whose alignment container it is part of; -1 at the lane's start
};

# the width an item takes stacking along the inline axis: its own
# (it does not stretch), fitting the container
lanesw(k: ref Box, cw: int): int
{
	w := specw(k, k.st.width, cw);
	if(w >= 0)
		return clampw(k, w, cw);
	if(k.kind == Kreplaced) {
		(rw, nil) := replacedsize(k, cw, -1);
		return clampw(k, rw + hextra(k), cw);
	}
	(mn, mx) := intrinsic(k);
	if(k.kind == Kreplaced && k.svg && k.iw == 0 && k.ih == 0)
		mn = mgs(k);	# no natural width: the default size is contained in the room there is (Images 3 §4.3; align-items-007)
	return clampw(k, fit(mn, mx, cw) - mgs(k), cw);
}

# an orthogonal lanes item laid out across a lane ah high: its inline
# size the lane's; its width, as measured before (its lines there
# overflow it: row-explicit-placement-008), or what its lines take at
# that height where that is more
lanesorth(l: ref L, k: ref Box, cw, ah: int)
{
	(osb, osh) := (stretchbox, stretchbh);
	# stretched to the lane where it is aligned so; otherwise it fits
	# its content in it (place-items: start; row-item-percentage-sizes-003)
	al := k.st.alignself;
	if(al == Style->ALauto && k.parent != nil)
		al = k.parent.st.alignitems;
	if(al == Style->ALnormal || al == Style->ALstretch)
		(stretchbox, stretchbh) = (k, ah - k.mt - k.mb);
	w := k.w;
	if(k.st.width.kind == Style->Lauto) {
		# wrapped to a lane shorter than it is: wider
		# (grid-lanes rows-003-mix2)
		(rw, nil) := replacedsize(k, cw, ah - k.mt - k.mb);
		w = max(w, clampw(k, rw + hextra(k), cw));
	}
	layblock(l, k, cw, ah, nil, 0, 0);
	k.w = w;
	(stretchbox, stretchbh) = (osb, osh);
}

laylanes(l: ref L, b: ref Box, cbw, cbh: int)
{
	st := b.st;
	cw := b.w - hextra(b);
	if(cw < 0)
		cw = 0;
	sh := specheight(b, cbh);
	ch := -1;
	if(sh >= 0)
		ch = clamph(b, sh, cbh) - vextra(b);
	else if(st.height.kind == Style->Lauto && b.subrh == nil && (rh := ratioh(b, b.w)) >= 0)
	{
		sh = clamph(b, rh, cbh);	# from its width through its ratio, as a grid's (column-auto-repeat-003)
		ch = sh - vextra(b);
	} else if(st.height.kind == Style->Lauto && b.subrh == nil && (c := containh(b)) >= 0) {
		sh = clamph(b, c, cbh);	# size containment's, definite, as a grid's (grid-lanes-contain-intrinsic-size-row-002)
		ch = sh - vextra(b);
	}
	colgap := 0;
	rowgap := 0;
	if(st.colgap.kind != Style->Lnormal)
		colgap = res(st.colgap, cw);
	if(st.rowgap.kind != Style->Lnormal)
		rowgap = res(st.rowgap, nz(ch));
	down := lanesdown(b);
	fillrev := st.lanesdir & 4;
	trackrev := st.lanesdir & 8;
	# the grid axis: its tracks, size and gap; the stacking axis: its size and gutter
	tmpl := st.gridcols;
	auto := st.autocols;
	avail := cw;
	tgap := colgap;
	savail := ch;
	sgap := rowgap;
	if(!down) {
		tmpl = st.gridrows;
		auto = st.autorows;
		avail = ch;
		tgap = rowgap;
		savail = cw;
		sgap = colgap;
	}
	# subgrid where no grid gives it tracks is none, its line names
	# too (Grid 2 §9.1, as laygrid has it; column-line-names-011)
	if(down && st.subcols && b.subcw == nil || !down && st.subrows && b.subrh == nil)
		tmpl = nil;
	# an auto-repeat of intrinsic lanes: as many as fill at the size
	# lanesrep finds; min-content lanes by min-content contributions
	rk := 0;
	for(i := 0; i < len b.kids; i++)
		if(!isabs(b.kids[i]))
			rk++;
	rmx := array[rk] of int;
	rmn := array[rk] of int;
	rsp := array[rk] of int;
	rk = 0;
	for(i = 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k))
			continue;
		edges(k, cw);
		kmn, kmin: int;
		span: int;
		if(down) {
			(kmin, kmn) = contribution(k);
			(ka0, ka1) := gridspan(k.st.colstart, k.st.colend, nil, 0, nil, 1);
			span = spanof(ka0, ka1, k.st.colstart, k.st.colend);
		} else {
			# (a percentage height is of a lane not yet sized: auto,
			# row-auto-repeat-auto-002)
			kmn = specheight(k, -1);
			if(kmn < 0) {	# its height at its width
				k.w = lanesw(k, cw);
				layblock(l, k, cw, -1, nil, 0, 0);
				kmn = k.h;
			}
			kmn += k.mt + k.mb;
			kmin = kmn;
			(ka0, ka1) := gridspan(k.st.rowstart, k.st.rowend, nil, 0, nil, 0);
			span = spanof(ka0, ka1, k.st.rowstart, k.st.rowend);
		}
		rmx[rk] = kmn;
		rmn[rk] = kmin;
		rsp[rk] = span;
		rk++;
	}
	lanesrep(tmpl, avail, tgap, rmx, rmn, rsp);
	tfloor := -1;
	if(avail < 0)
		tfloor = repfloor(b, down, pcth);
	(tr, names) := tracksmin(tmpl, avail, tgap, tfloor);
	if(avail < 0 && tfloor < 0 && !down && (st.maxheight.kind == Style->Lpx && st.maxheight.pct == 0.0) &&
	   (mh := spech(b, st.maxheight, cbh) - vextra(b)) >= 0)
		(tr, names) = tracks(tmpl, mh, tgap);	# a definite maximum: as many repetitions as fit it (Grid §7.2.3.2; grid-lanes rows-006)
	repsize = 0.0;
	repmin = 0.0;
	replanes = 0;
	# lanes that are a subgrid's: its parent's tracks
	if(down && b.subcw != nil)
		(tr, names, tgap, nil) = subowntracks(b, 1);
	else if(!down && b.subrh != nil)
		(tr, names, tgap, nil) = subowntracks(b, 0);
	tpct := anypct(tr);
	if(len tr == 0)
		tr = growtracks(tr, 1, auto, avail);

	# the children in order-modified document order, which is the
	# painting order too (Grid 2 §10.1); absolutely positioned
	# children are not items and keep their places
	for(oi := 1; oi < len b.kids; oi++)
		for(om := oi; om > 0 && orderof(b.kids[om]) < orderof(b.kids[om-1]); om--)
			(b.kids[om], b.kids[om-1]) = (b.kids[om-1], b.kids[om]);
	# the items, with their lines where those are definite; lines
	# before the first make implicit lanes before it, as a grid's do
	# (column-auto-repeat-015)
	gi: list of ref Gi;
	raw := 0;
	if(down)
		raw = b.subcw == nil && !st.subcols;
	else
		raw = b.subrh == nil && !st.subrows;
	lead := 0;
	for(i = 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k))
			continue;	# placed once the tracks are: gridabs
		ks := k.st;
		g := ref Gi(k, -1, -1, -1, -1, 0, 0, 0, 0);
		gridraw = raw;
		if(down)
			(g.c0, g.c1) = gridspan(ks.colstart, ks.colend, names, len tr, nil, 1);
		else
			(g.r0, g.r1) = gridspan(ks.rowstart, ks.rowend, names, len tr, nil, 0);
		gridraw = 0;
		(a0, a1) := glines(g, down);
		if(a0 == AUTO) {
			setlines(g, down, -1, -1);
			(a0, a1) = (-1, -1);
		} else if(raw) {
			if(a0 < lead)
				lead = a0;
			gi = g :: gi;
			if(a1 > len tr)
				tr = growtracks(tr, a1, auto, avail);
			continue;
		}
		if(a1 > len tr)
			tr = growtracks(tr, a1, auto, avail);
		# an auto-placed item spanning more lanes than there are makes
		# the rest, implicit (as a grid's)
		if(a0 < 0) {
			sp := spanof(g.r0, g.r1, ks.rowstart, ks.rowend);
			if(down)
				sp = spanof(g.c0, g.c1, ks.colstart, ks.colend);
			if(sp > len tr && sp <= MAXTRACKS)
				tr = growtracks(tr, sp, auto, avail);
		}
		gi = g :: gi;
	}
	if(lead < 0) {
		lead = -lead;
		if(lead > MAXTRACKS)
			lead = MAXTRACKS;
		tr = leadtracks(tr, lead, auto, avail);
		names = leadnames(names, lead);
		for(gl := gi; gl != nil; gl = tl gl) {
			(a0, a1) := glines(hd gl, down);
			if(a0 != -1 || a1 != -1)
				setlines(hd gl, down, a0 + lead, a1 + lead);
		}
	}
	n := len tr;
	items := array[len gi] of ref Gi;
	for(i = len items - 1; i >= 0; i--) {
		items[i] = hd gi;
		gi = tl gi;
	}
	# reversed tracks: the template and the lines an item names are
	# physical, the lanes filled from the end (column-reverse-001);
	# below the tracks are in the order they fill
	if(trackrev) {
		rtr := array[n] of ref Track;
		for(i = 0; i < n; i++)
			rtr[i] = tr[n - 1 - i];
		tr = rtr;
		for(i = 0; i < len items; i++) {
			(a0, a1) := glines(items[i], down);
			if(a0 >= 0) {
				(a0, a1) = phys(a0, a1, n, 1);
				setlines(items[i], down, a0, a1);
			}
		}
	}
	spans := array[len items] of int;
	for(i = 0; i < len items; i++) {
		g := items[i];
		ks := g.box.st;
		(a0, a1) := glines(g, down);
		if(down)
			spans[i] = spanof(a0, a1, ks.colstart, ks.colend);
		else
			spans[i] = spanof(a0, a1, ks.rowstart, ks.rowend);
		if(spans[i] > n)
			spans[i] = n;
	}
	# an auto-fit repeat's lanes that no item is placed in collapse,
	# before the auto-placed items are, which cannot go in them: those
	# before the Nth, N the auto-placed items' spans added up, count as
	# occupied (Grid 3 §3.3.1)
	nauto := 0;
	for(i = 0; i < len items; i++)
		if(glines(items[i], down).t0 < 0)
			nauto += spans[i];
	shut := array[n] of {* => 0};
	t: int;
	for(t = 0; t < n; t++) {
		if(tr[t].fit != 1)
			continue;
		used := 0;
		for(i = 0; i < len items && !used; i++) {
			(a0, a1) := glines(items[i], down);
			if(a0 >= 0 && a0 <= t && t < a1)
				used = 1;
		}
		if(t < nauto)
			used = 1;
		if(!used) {
			tr[t].fit = 2;
			tr[t].lo = Tsz(Tfixed, 0.0);
			tr[t].hi = Tsz(Tfixed, 0.0);
			shut[t] = 1;
		}
	}

	# track sizing: an item not yet placed may land in any lane, so it
	# contributes as if placed at every start it could have (Grid 3 §5)
	sz: list of ref Gi;
	for(i = 0; i < len items; i++) {
		g := items[i];
		g.box.subcw = nil;
		g.box.subrh = nil;
		(a0, nil) := glines(g, down);
		if(a0 >= 0) {
			if(issubgrid(g.box, down)) {
				if(g.box.ml == 0 && g.box.mr == 0)
					edges(g.box, cw);
				for(sl := subitems(g.box, g, down, tgap); sl != nil; sl = tl sl)
					sz = hd sl :: sz;
			} else
				sz = g :: sz;
			continue;
		}
		# an auto-placed subgrid's items at its edges, each with the
		# most edge it was given in any one lane
		ex: list of ref Gi;
		for(t := 0; t + spans[i] <= n; t++) {
			if(anyshut(shut, t, t + spans[i]))
				continue;	# not in a collapsed lane, where it cannot go (column-auto-repeat-auto-017)
			v := ref Gi(g.box, -1, -1, -1, -1, 0, 0, 0, 0);
			setlines(v, down, t, t + spans[i]);
			if(issubgrid(g.box, down)) {
				for(sl := subitems(g.box, v, down, tgap); sl != nil; sl = tl sl) {
					u := hd sl;
					sz = u :: sz;
					(u0, u1) := glines(u, down);
					if(u.extra <= 0 || u1 - u0 != 1)
						continue;
					for(el := ex; el != nil; el = tl el)
						if((hd el).box == u.box && (hd el).empty == u.empty)
							break;
					if(el == nil)
						ex = ref *u :: ex;
					else if(u.extra > (hd el).extra)
						(hd el).extra = u.extra;
				}
			} else
				sz = v :: sz;
		}
		# which they could bring to any lane they may land in (Grid 3
		# §5, as the lanes' intrinsic size has it: column- and
		# row-subgrid-extra-margin-002, -004)
		for(; ex != nil; ex = tl ex)
			for(t = 0; t < n; t++)
				if(!shut[t]) {
					v := ref *hd ex;
					setlines(v, down, t, t + 1);
					sz = v :: sz;
				}
	}
	sizing := array[len sz] of ref Gi;
	for(i = len sizing - 1; i >= 0; i--) {
		sizing[i] = hd sz;
		sz = tl sz;
	}
	if(down) {
		for(i = 0; i < len items; i++)
			edges(items[i].box, cw);
	} else {
		# stacking along the inline axis: the items' own widths, and
		# their heights at those, size the rows
		for(i = 0; i < len items; i++) {
			k := items[i].box;
			edges(k, cw);
			k.w = lanesw(k, cw);
			layblock(l, k, cw, -1, nil, 0, 0);	# (a percentage height of a lane not sized yet: auto)
		}
	}
	lsh: array of int;
	if(!down)	# a lane's items aligned by baselines are that much taller
		(nil, nil, nil, lsh) = baseshims(sizing, n, st);
	else if(!trackrev)	# and a lane's aligned across (grid-lanes-grid-item-self-baseline-002a)
		(nil, lsh) = colbaseshims(sizing, n, st, 1, b.subbase, b.subbown);
	(lmx, lown) := (cbmx, cbown);
	if(!down || trackrev)
		(lmx, lown) = (nil, nil);
	for(i = 0; i < len lsh && down; i++)
		sizing[i].extra += lsh[i];
	sizetracks(tr, sizing, down, avail, tgap, b);
	for(i = 0; i < len lsh; i++)
		sizing[i].extra -= lsh[i];
	tsumr := 0.0;	# the tracks' sizes summed whole, as a grid's
	for(i = 0; i < n; i++)
		tsumr += tr[i].base;
	tsum := tgap * ngaps(tr) + ir(tsumr);
	tsum0 := tsum;	# the container's size across, which percentage rows do not change
	lsfr := 0.0;
	for(i = 0; i < n; i++)
		if(tr[i].hi.kind == Tfr)
			lsfr += tr[i].hi.v;
	if(!down && ch < 0 && !tpct && lsfr > 0.0 && lsfr < 1.0 && b.subrh == nil) {
		# flexible rows whose factors sum below 1: sized again in the
		# height the first sizing gave, as a grid's (grid-lanes-fr-rows-indefinite-001)
		(again, nil) := tracks(tmpl, tsum, tgap);
		again = growtracks(again, n, auto, tsum);
		sizetracks(again, sizing, 0, tsum, tgap, b);
		tr = again;
	} else if(!down && ch < 0 && tpct) {
		# percentage rows in a container whose height they decide:
		# auto for that height, then resolved against it (Grid 2 §7.2.1)
		(again, nil) := tracks(tmpl, tsum, tgap);
		again = growtracks(again, n, auto, tsum);
		sizetracks(again, sizing, 0, tsum, tgap, b);
		tr = again;
	}
	if(!down && ch < 0 && b.subrh == nil && st.rowgap.kind != Style->Lnormal && res(st.rowgap, 0) != res(st.rowgap, 1000))
		tgap = res(st.rowgap, clamph(b, tsum0 + vextra(b), cbh) - vextra(b));	# a percentage row gap, as a grid's (row-percentage-gap-001, -002)
	# tracks in their physical order
	ptr := tr;
	if(trackrev) {
		ptr = array[n] of ref Track;
		for(i = 0; i < n; i++)
			ptr[i] = tr[n - 1 - i];
	}
	tavail := avail;
	if(tavail < 0)
		tavail = tsum0;
	talign := st.justifycontent;
	if(!down)
		talign = st.aligncontent;
	pos := trackpos(ptr, tgap, tavail, flowal(talign, trackrev));
	tclip := st.overflowy == Style->Oclip;
	if(down)
		tclip = st.overflowx == Style->Oclip;
	if(trackrev && avail >= 0 && (talign == Style->ALnormal || talign == Style->ALstretch) && isscroller(b) && !tclip) {
		# in a scroll container, tracks from the end that overflow do so
		# at the start, its scroll origin at the end
		# (grid-lanes-overflow-reverse-001), but for an axis it clips
		# (-004); elsewhere they overflow at the end
		# (column-reverse-dense-packing-multi-span-004)
		fused := real (tgap * ngaps(ptr));
		for(i = 0; i < n; i++)
			fused += ptr[i].base;
		used := ir(fused);	# not the rounded tracks': they can pass it by a pixel (column-reverse-002)
		if(used > tavail) {
			for(i = 0; i <= n; i++)
				pos[i] -= used - tavail;
			for(i = 0; i < n; i++)
				ptr[i].endp -= used - tavail;
		}
	}

	# the stacking axis: each item's size along it
	o := array[len items] of int;
	awat := array[len items] of {* => -1};	# the lane width an item was laid out at
	ahat := array[len items] of {* => -1};	# an orthogonal item's: the lane height
	orw := array[len items] of {* => 0};	# and its width before
	for(i = 0; i < len items; i++) {
		g := items[i];
		k := g.box;
		ks := k.st;
		if(down) {
			# its width is settled once its lane is: lay it out at
			# the narrowest area it might get, for its height
			(a0, a1) := glines(g, down);
			aw := 0;
			if(a0 >= 0) {
				(p0, p1) := phys(a0, a1, n, trackrev);
				aw = areaw(ptr, pos, p0, p1, tgap);
			} else {
				aw = -1;
				for(t := 0; t + spans[i] <= n; t++) {
					if(anyshut(shut, t, t + spans[i]))
						continue;
					(p0, p1) := phys(t, t + spans[i], n, trackrev);
					w := areaw(ptr, pos, p0, p1, tgap);
					if(aw < 0 || w < aw)
						aw = w;
				}
			}
			edges(k, aw);
			if(a0 >= 0)
				lanessubp(k, ptr, names, a0, a1, n, trackrev, tgap, down);
			k.w = gridw(k, aw, b);
			layblock(l, k, aw, -1, nil, 0, 0);
			o[i] = k.h + k.mt + k.mb;
			awat[i] = aw;
		} else {
			if(k.kind == Kreplaced && ks.width.kind == Style->Lauto && ks.height.pct != 0.0) {
				# a replaced item's percentage height is of its lane,
				# sized now: its width follows through its ratio
				# (row-auto-repeat-auto-023)
				(a0, a1) := glines(g, down);
				ah := -1;
				if(a0 >= 0) {
					(p0, p1) := phys(a0, a1, n, trackrev);
					ah = areaw(ptr, pos, p0, p1, tgap);
				} else
					for(t := 0; t + spans[i] <= n; t++) {
						if(anyshut(shut, t, t + spans[i]))
							continue;
						(p0, p1) := phys(t, t + spans[i], n, trackrev);
						h := areaw(ptr, pos, p0, p1, tgap);
						if(ah < 0 || h < ah)
							ah = h;
					}
				if(ah >= 0) {
					(rw, nil) := replacedsize(k, cw, ah - k.mt - k.mb);
					k.w = clampw(k, rw + hextra(k), cw);
				}
			} else if(issubgrid(k, 0) && ks.width.kind == Style->Lauto) {
				# a subgrid's rows are its lane's, sized now: its
				# width is its content's in them (its items' percentage
				# heights, row-auto-placed-subgrid-inherited-tracks-001);
				# auto-placed, in the first lane it might take
				(a0, a1) := glines(g, down);
				if(a0 < 0)
					for(t := 0; t + spans[i] <= n && a0 < 0; t++)
						if(!anyshut(shut, t, t + spans[i]))
							(a0, a1) = (t, t + spans[i]);
				if(a0 >= 0)
					lanessubw(k, ptr, pos, names, a0, a1, n, trackrev, tgap, cw);
			} else if(k.orth != nil && ks.height.kind == Style->Lauto) {
				# an orthogonal item's inline size is its lane's
				# height, sized now; its width, its contribution, as
				# measured before (its lines there overflow it:
				# row-explicit-placement-008), or what its lines take
				# at that height where that is more
				(a0, a1) := glines(g, down);
				ah := -1;
				if(a0 >= 0) {
					(p0, p1) := phys(a0, a1, n, trackrev);
					ah = areaw(ptr, pos, p0, p1, tgap);
				} else
					for(t := 0; t + spans[i] <= n; t++) {
						if(anyshut(shut, t, t + spans[i]))
							continue;
						(p0, p1) := phys(t, t + spans[i], n, trackrev);
						h := areaw(ptr, pos, p0, p1, tgap);
						if(ah < 0 || h < ah)
							ah = h;
					}
				if(ah >= 0) {
					(ahat[i], orw[i]) = (ah, k.w);
					lanesorth(l, k, cw, ah);
				}
			}
			o[i] = k.w + k.ml + k.mr;
		}
	}

	# placement: into the shortest lane, or the first within the tolerance
	# at or after the cursor (Grid 3 §4)
	tol := lanestol(b, avail);
	dense := st.lanespack;
	ls := newlanes(n, sgap, tol, dense);
	ls.shut = shut;
	ext := array[len items] of {* => -1};	# where an item's alignment container ends, if room follows it
	y := array[len items] of int;
	lf := array[n] of {* => 0.0};	# what each lane's items so far were rounded by
	ifr := array[len items] of {* => 0.0};	# and each item's start
	for(i = 0; i < len items; i++) {
		g := items[i];
		(a0, a1) := glines(g, down);
		span := spans[i];
		if(a0 < 0) {
			a0 = ls.choose(span, o[i]);
			a1 = a0 + span;
			setlines(g, down, a0, a1);
		}
		if(down) {
			# its lane is settled: its width, and so its height, may
			# differ from the narrowest it was measured at
			(p0, p1) := phys(a0, a1, n, trackrev);
			aw := areaw(ptr, pos, p0, p1, tgap);
			if(aw != awat[i] || issubgrid(g.box, 1) && g.box.subcw == nil) {
				k := g.box;
				edges(k, aw);
				lanessubp(k, ptr, names, a0, a1, n, trackrev, tgap, down);
				if(issubgrid(k, 1))
					(k.subbase, k.subbown) = subbaselines(k, a0, a1, lmx, lown);
				k.w = gridw(k, aw, b);
				layblock(l, k, aw, -1, nil, 0, 0);
				o[i] = k.h + k.mt + k.mb;
				awat[i] = aw;
			}
		} else if(ahat[i] >= 0) {
			# an orthogonal item measured in the shortest lane it
			# might take: laid out again in the one it took
			# (grid-lanes rows-003-mix1)
			(p0, p1) := phys(a0, a1, n, trackrev);
			ah := areaw(ptr, pos, p0, p1, tgap);
			if(ah != ahat[i]) {
				k := g.box;
				k.w = orw[i];
				lanesorth(l, k, cw, ah);
				o[i] = k.w + k.ml + k.mr;
			}
		} else if(issubgrid(g.box, 0) && g.box.st.width.kind == Style->Lauto) {
			# a subgrid measured in a lane it might take: again in
			# the one it took
			lanessubw(g.box, ptr, pos, names, a0, a1, n, trackrev, tgap, cw);
			o[i] = g.box.w + g.box.ml + g.box.mr;
		}
		y[i] = fitsat(a0, a1, o[i], ls.run, ls.gaps, dense);
		# along a row of lanes, an item straight after the one before
		# is where that one ends unrounded, as a flex row's items
		# (filling in reverse, from the end: its start short by those
		# after it and its own)
		fracs := !down && !st.dirrtl;
		at := 0.0;
		if(fracs)
			for(t := a0; t < a1; t++)
				if(y[i] == ls.run[t])
					at = lf[t];
		ls.take(i, a0, a1, y[i], o[i], ext);
		if(fracs) {
			bf := boxfrac(g.box);
			ifr[i] = at;
			if(fillrev)
				ifr[i] = -(at + bf);
			for(t = a0; t < a1; t++)
				lf[t] = at + bf;
		}
	}
	last := ls.last;
	range := 0;
	for(i = 0; i < len items; i++)
		if(y[i] + o[i] > range)
			range = y[i] + o[i];

	# the stacking range in the container, aligned as a whole
	size := savail;
	if(size < 0)
		size = range;
	free := size - range;
	off := 0;
	sclip := st.overflowx == Style->Oclip;	# the stacking axis clipped
	if(down)
		sclip = st.overflowy == Style->Oclip;
	if(free > 0) {
		al := st.aligncontent;
		if(!down)
			al = st.justifycontent;
		case flowal(al, fillrev) {
		Style->ALend or Style->ALright =>
			off = free;
		Style->ALcenter or Style->ALaround or Style->ALevenly =>
			off = free/2;	# (distributed: one subject, its fallback, Align 3 §4.3; row-subgrid-grid-gap-006)
		Style->ALnormal or Style->ALstretch =>
			if(fillrev)
				off = free;
		}
	} else if(free < 0 && fillrev && savail >= 0 && !(sclip && isscroller(b))) {
		# filled from the end, what overflows does so at the start
		# (row-fill-reverse-definite-size-002), where a scroll
		# container cannot scroll to it (grid-lanes-overflow-reverse-001),
		# but for an axis clipped in a scroll container (-005)
		al := st.aligncontent;
		if(!down)
			al = st.justifycontent;
		case flowal(al, fillrev) {
		Style->ALnormal or Style->ALstretch =>
			off = free;
		}
	}
	# the last item in a lane has the room to the container's end
	last0 := range + off;
	if(!fillrev)
		last0 = size - off;
	for(t = 0; t < n; t++)
		if(last[t] >= 0 && ext[last[t]] < 0)
			ext[last[t]] = last0;
	# an item with room after it (before a spanning item, or the last
	# in its lane) aligns within that room (Grid 3 §7.2) if asked to;
	# start and end name the container's physical edges, which
	# stacking in reverse swaps
	for(i = 0; i < len items; i++) {
		g := items[i];
		k := g.box;
		ks := k.st;
		room := ext[i] - (y[i] + o[i]);
		if(room <= 0)
			continue;
		as := ks.alignself;
		if(as == Style->ALauto)
			as = st.alignitems;
		if(!down) {
			as = ks.justifyself;
			if(as == Style->ALauto)
				as = st.justifyitems;
		}
		if(as == Style->ALnormal)
			continue;
		as = flowal(as, fillrev);
		if(fillrev)
			case as {
			Style->ALstart or Style->ALleft =>	as = Style->ALend;
			Style->ALend or Style->ALright =>	as = Style->ALstart;
			}
		case as {
		Style->ALstretch =>
			if(k.kind == Kreplaced)
				break;
			if(down) {
				if(ks.height.kind == Style->Lauto && ks.mt.kind != Style->Lauto && ks.mb.kind != Style->Lauto) {
					(a0, a1) := glines(g, down);
					(p0, p1) := phys(a0, a1, n, trackrev);
					aw := areaw(ptr, pos, p0, p1, tgap);
					imposeh(l, k, clamph(k, k.h + room, -1), aw, k.h + room);
					o[i] = k.h + k.mt + k.mb;
				}
			} else if(ks.width.kind == Style->Lauto && ks.ml.kind != Style->Lauto && ks.mr.kind != Style->Lauto) {
				k.w = clampw(k, k.w + room, cw);
				layblock(l, k, cw, ch, nil, 0, 0);
				o[i] = k.w + k.ml + k.mr;
			}
		Style->ALend or Style->ALright =>
			y[i] += room;
		Style->ALcenter =>
			y[i] += (room+1)/2;	# half a pixel rounds up, as Chrome snaps it
		}
	}

	# stacked down, a lane as wide as its item's text rounded is that
	# much wider or narrower in fact: those after it to the fraction,
	# as a grid's columns (gcf)
	tcf := array[n + 1] of {* => 0.0};
	if(down && !st.dirrtl && !trackrev) {
		# a lane's width unrounded: its items' largest max-content
		# contribution, unrounded (as a block's fmx)
		lmx := array[n] of {* => 0.0};
		for(i = 0; i < len items; i++) {
			g := items[i];
			(a0, a1) := glines(g, down);
			if(a1 != a0 + 1 || a0 < 0 || a0 >= n)
				continue;
			(nil, kmx) := contribution(g.box);
			if((f := real kmx + kidfrac(g.box, kmx)) > lmx[a0])
				lmx[a0] = f;
		}
		for(i = 0; i < n; i++) {
			aw := areaw(ptr, pos, i, i + 1, tgap);
			if(ir(lmx[i]) == aw)
				tcf[i + 1] = lmx[i] - real aw;
		}
		for(i = 1; i <= n; i++)
			tcf[i] += tcf[i-1];
	}
	# along a row of lanes, the items of a lane, and of the subgrids in
	# it, sharing its first or last baseline (a lane is a row of a grid)
	lbs: list of (ref Box, int, int);
	lrb: array of int;
	lab: array of int;
	opshims := pshims;
	if(!down) {
		pl: list of ref Gi;
		for(i = 0; i < len items; i++) {
			g := items[i];
			if(issubgrid(g.box, 0))
				for(sl := subitems(g.box, g, 0, tgap); sl != nil; sl = tl sl)
					pl = hd sl :: pl;
			else
				pl = g :: pl;
		}
		pa := array[len pl] of ref Gi;
		for(i = len pa - 1; i >= 0; i--) {
			pa[i] = hd pl;
			pl = tl pl;
		}
		sh: array of int;
		(lrb, nil, lab, sh) = baseshims(pa, n, st);
		for(i = 0; i < len pa; i++) {
			pa[i].extra -= sh[i];
			if((bk := gridbaseline(pa[i], st)) != 0 && pa[i].r0 >= 0 && pa[i].r0 < n)
				lbs = (pa[i].box, bk, sh[i]) :: lbs;
		}
		pshims = lbs;
		for(l2 := opshims; l2 != nil; l2 = tl l2)
			pshims = hd l2 :: pshims;
	}
	# down the lanes, the items of a lane sharing a baseline across it
	# as a grid's column's do (colbaseshims)
	lbside, lbshim: array of int;
	if(down && !trackrev) {
		tg := array[len items] of ref Gi;
		for(i = 0; i < len items; i++) {
			(a0, a1) := glines(items[i], down);
			tg[i] = ref Gi(items[i].box, 0, 1, a0, a1, 0, items[i].empty, 0, 0);
		}
		(lbside, lbshim) = colbaseshims(tg, n, st, 0, lmx, lown);
	}
	# place each item: its lane, and its position along the stack
	for(i = 0; i < len items; i++) {
		g := items[i];
		k := g.box;
		ks := k.st;
		(a0, a1) := glines(g, down);
		(p0, p1) := phys(a0, a1, n, trackrev);
		p := off + y[i];
		if(fillrev)
			p = off + range - (y[i] + o[i]);
		aw := cw;
		ah := ch;
		if(down) {
			ax := pos[p0];
			aw = areaw(ptr, pos, p0, p1, tgap);
			js := ks.justifyself;
			if(js == Style->ALauto)
				js = st.justifyitems;
			js = flowal(js, trackrev);
			x := ax + k.ml + crossoff(js, aw, k.w + k.ml + k.mr);
			if(lbside != nil && lbside[i] == 1)
				x = ax + k.ml + lbshim[i];
			else if(lbside != nil && lbside[i] == 2)
				x = ax + aw - k.mr - k.w - lbshim[i];
			if(ks.ml.kind == Style->Lauto && ks.mr.kind == Style->Lauto)
				x = ax + (aw - k.w)/2;
			if(st.dirrtl) {
				# the lanes run from the right, as a grid's columns do
				# (grid-lanes-item-placement-004)
				x = cw - ax - aw + k.ml + (aw - k.w - k.ml - k.mr) - crossoff(js, aw, k.w + k.ml + k.mr);
				if(js == Style->ALleft || js == Style->ALright)
					x = cw - ax - aw + k.ml + crossoff(js, aw, k.w + k.ml + k.mr);
				if(ks.ml.kind == Style->Lauto && ks.mr.kind == Style->Lauto)
					x = cw - ax - aw + (aw - k.w)/2;
				if(lbside != nil && lbside[i] == 1)
					x = cw - ax - aw + k.ml + lbshim[i];	# (physical, as a grid's)
				else if(lbside != nil && lbside[i] == 2)
					x = cw - ax - k.mr - k.w - lbshim[i];
			}
			pf := 0.0;
			if(p0 < len tcf)
				pf = tcf[p0];
			if(!st.dirrtl && !(ks.ml.kind == Style->Lauto && ks.mr.kind == Style->Lauto) &&
			   (e := aw - k.w - k.ml - k.mr) > 0 && crossoff(js, aw, k.w + k.ml + k.mr) == e && p1 < len tcf)
				pf = tcf[p1] - boxfrac(k);	# at its lane's end unrounded, as a grid item there
			x += ir(pf);
			k.pfx = pf - real ir(pf);
			k.x = b.bl + b.pl + x;
			k.y = b.bt + b.pt + p + k.mt;
			ah = o[i];
		} else {
			ay := pos[p0];
			ah = areaw(ptr, pos, p0, p1, tgap);
			as := ks.alignself;
			if(as == Style->ALauto)
				as = st.alignitems;
			as = flowal(as, trackrev);
			lanessubp(k, ptr, names, a0, a1, n, trackrev, tgap, down);
			if(!issubgrid(k, 0) && (ks.height.pct != 0.0 || ks.height.kind == Style->Lcalc || ks.minheight.pct != 0.0 || ks.maxheight.pct != 0.0))
				layblock(l, k, cw, ah, nil, 0, 0);	# its percentages are of its lanes, now sized (Grid 3 §5)
			if(issubgrid(k, 0))
				imposeh(l, k, ah - k.mt - k.mb, k.w, ah);
			else if((as == Style->ALnormal || as == Style->ALstretch) && ks.height.kind == Style->Lauto &&
			   ks.mt.kind != Style->Lauto && ks.mb.kind != Style->Lauto && (k.kind != Kreplaced || k.orth != nil))
				imposeh(l, k, clamph(k, ah - k.mt - k.mb, ah), k.w, ah);	# (an orthogonal item's shell too: its inner box follows)
			yy := ay + k.mt + crossoff(as, ah, k.h + k.mt + k.mb);
			if(ks.mt.kind == Style->Lauto && ks.mb.kind == Style->Lauto)
				yy = ay + (ah - k.h)/2;
			else if(((pbk, psh) := pshimof(opshims, k)).t0 != 0) {
				# a subgrid's item in its parent's group
				if(pbk == 1)
					yy = ay + psh + k.mt;
				else
					yy = ay + ah - psh - k.mb - k.h;
			} else if((bk := lanebaseline(g, st, down)) == 1)
				yy = ay + pshimof(lbs, k).t1 + k.mt;
			else if(bk == 2)	# (safe: from the start if too tall)
				yy = ay + max(ah - lrb[2*a1 - 1], lab[a1-1] * (a1 == a0 + 1)) + itemlastbase(k) - k.mb - k.h;
			if(st.dirrtl)
				p = size - p - o[i];
			pr := real p + ifr[i];
			k.x = b.bl + b.pl + ir(pr) + k.ml;
			k.pfx = pr - real ir(pr);
			k.y = b.bt + b.pt + yy;
			aw = o[i];
		}
		relative(k, aw, ah);
	}
	pshims = opshims;
	h := sh;
	if(h < 0) {
		h = range;
		if(!down)
			h = tsum0;
		h += vextra(b);
		if((c := containh(b)) >= 0)
			h = c;
		if((fill := quirkfill(l, b, cbh)) > h)
			h = fill;
	}
	b.h = clamph(b, h, cbh);
	none := array[0] of ref Track;
	if(down)
		gridabs(l, b, ptr, pos, tgap, names, n, none, nil, 0, nil, 0, nil);
	else
		gridabs(l, b, none, nil, 0, nil, 0, ptr, pos, tgap, names, n, nil);
}

# flow-start and flow-end name the ends of the flow in an axis: the
# physical start and end, unless that axis runs in reverse
flowal(a, rev: int): int
{
	case a {
	Style->ALflowstart =>
		if(rev)
			return Style->ALend;
		return Style->ALstart;
	Style->ALflowend =>
		if(rev)
			return Style->ALstart;
		return Style->ALend;
	}
	return a;
}

# the tie threshold: positions within it of the shortest count as
# equally good; normal is 1em, a percentage is of the grid axis
lanestol(b: ref Box, avail: int): int
{
	st := b.st;
	case st.tolerance.kind {
	Style->Lnormal =>	return ir(st.fontsize);
	Style->Lnone =>		return 16r3fffffff;
	}
	return res(st.tolerance, nz(avail));
}

# The lanes as items are placed in them: where each lane's next item
# starts, the room spanning items skipped (for dense packing), and the
# auto-placement cursor.
Lanes: adt {
	n, sgap, tol, dense:	int;
	run:	array of int;		# where the next item in each lane starts
	last:	array of int;		# the last item placed in each lane
	gaps:	array of list of ref Gap;
	cursor:	int;
	shut:	array of int;	# collapsed: no item is placed in it
	choose:	fn(s: self ref Lanes, span, o: int): int;
	take:	fn(s: self ref Lanes, i, a0, a1, y, o: int, ext: array of int);
};

newlanes(n, sgap, tol, dense: int): ref Lanes
{
	return ref Lanes(n, sgap, tol, dense, array[n] of {* => 0}, array[n] of {* => -1}, array[n] of list of ref Gap, 0, array[n] of {* => 0});
}

# the shortest lanes for an item of that span and size, or the first
# within the tolerance at or after the cursor (Grid 3 §4), which only
# an item placed this way moves
Lanes.choose(s: self ref Lanes, span, o: int): int
{
	n := s.n;
	cand := array[n] of {* => -1};
	miny := -1;
	for(t := 0; t + span <= n; t++) {
		shut := 0;
		for(u := t; u < t + span; u++)
			shut |= s.shut[u];
		if(shut)
			continue;
		cand[t] = fitsat(t, t + span, o, s.run, s.gaps, s.dense);
		if(miny < 0 || cand[t] < miny)
			miny = cand[t];
	}
	best := -1;
	if(!s.dense)	# packing densely takes the first position, as a grid does
		for(t = s.cursor; t + span <= n && best < 0; t++)
			if(cand[t] >= 0 && cand[t] <= miny + s.tol)
				best = t;
	for(t = 0; t + span <= n && best < 0; t++)
		if(cand[t] >= 0 && cand[t] <= miny + s.tol)
			best = t;
	if(best < 0)
		best = 0;
	s.cursor = best + span;
	return best;
}

# item i takes lanes a0..a1-1 from y for o: what it skips stays as a
# gap, and a lane's running position never moves back (a negative
# margin ends an item above where it began)
Lanes.take(s: self ref Lanes, i, a0, a1, y, o: int, ext: array of int)
{
	sgap := s.sgap;
	end := y + o;
	for(t := a0; t < a1; t++) {
		if(y >= s.run[t]) {
			if(y - sgap > s.run[t])
				s.gaps[t] = ref Gap(s.run[t], y - sgap, s.last[t]) :: s.gaps[t];
			if(s.last[t] >= 0)
				ext[s.last[t]] = minext(ext[s.last[t]], y - sgap);	# the room before what follows it in any of its lanes
			if(end + sgap > s.run[t])
				s.run[t] = end + sgap;
			s.last[t] = i;
			continue;
		}
		# in a gap: what is left of it stays one
		left: list of ref Gap;
		for(gl := s.gaps[t]; gl != nil; gl = tl gl) {
			gp := hd gl;
			if(gp.a <= y && end <= gp.e) {
				if(y - sgap > gp.a)
					left = ref Gap(gp.a, y - sgap, gp.prev) :: left;
				if(gp.prev >= 0)
					ext[gp.prev] = minext(ext[gp.prev], y - sgap);
				if(end + sgap < gp.e)
					left = ref Gap(end + sgap, gp.e, i) :: left;
				ext[i] = minext(ext[i], gp.e);
			} else
				left = gp :: left;
		}
		s.gaps[t] = left;
	}
}

# a subgrid's own tracks in an axis: those its parent handed it, its
# gutters its own gap where it gives one (Grid 2 §9); and their sizes
subowntracks(b: ref Box, cols: int): (array of ref Track, array of list of string, int, array of int)
{
	gap := b.subrgap;
	own := b.subrh;
	names := b.subrnames;
	if(cols) {
		gap = b.subcgap;
		own = b.subcw;
		names = b.subcnames;
	}
	own = copyints(own);	# this layout may run again
	gs := subgap(b, cols, gap);
	if(gs >= 0 && pctgap(b.st, cols)) {
		# a percentage is of its content box, its tracks' (grid-gap-003)
		c := gap * nz(len own - 1);
		for(i := 0; i < len own; i++)
			c += own[i];
		if(cols)
			gs = res(b.st.colgap, c);
		else
			gs = res(b.st.rowgap, c);
	}
	if(gs >= 0) {
		regap(own, gs - gap);
		gap = gs;
	}
	return (fixedtracks(own), names, gap, own);
}

# a subgrid item of grid lanes gets the lanes it spans as its tracks
# (in their logical order) before it is laid out
lanessub(k: ref Box, tr: array of ref Track, names: array of list of string, a0, a1, gap, down: int)
{
	if(a0 < 0)
		return;
	# placed automatically, it inherits no line names: they are
	# not known when it is placed (Grid 3 §6)
	if(down && !definite(k.st.colstart, k.st.colend) || !down && !definite(k.st.rowstart, k.st.rowend))
		names = array[len names] of list of string;
	if(down && issubgrid(k, 1)) {
		k.subcw = subtracks(tracksizes(tr, a0, a1), k.ml + k.bl + k.pl, k.mr + k.br + k.pr);
		k.subcnames = mergenames(names, a0, a1, sublisting(k.st.gridcols, a1 - a0 + 1));
		k.subcgap = gap;
		# the lanes in their physical order: one of rtl takes them
		# reversed, as its own, and mirrors them (column-subgrid-writing-direction-001)
		k.subcrev = k.st.dirrtl && !islanes(k);
		if(k.subcrev) {
			k.subcw = subtracks(revints(tracksizes(tr, a0, a1)), k.mr + k.br + k.pr, k.ml + k.bl + k.pl);
			nl := max(len names, len tr + 1);
			k.subcnames = mergenames(revnames(names, nl), nl - 1 - a1, nl - 1 - a0, sublisting(k.st.gridcols, a1 - a0 + 1));
		}
	} else if(!down && issubgrid(k, 0)) {
		k.subrh = subtracks(tracksizes(tr, a0, a1), k.mt + k.bt + k.pt, k.mb + k.bb + k.pb);
		k.subrnames = mergenames(names, a0, a1, sublisting(k.st.gridrows, a1 - a0 + 1));
		k.subrgap = gap;
	}
}

# whether a placement names a line
definite(s, e: Style->Gline): int
{
	return !s.span && (s.n != 0 || s.name != nil) || !e.span && (e.n != 0 || e.name != nil);
}

# lines a0..a1 in the tracks' physical order
# a subgrid's lines, the tracks and names in their physical order
lanessubp(k: ref Box, ptr: array of ref Track, names: array of list of string, a0, a1, n, rev, tgap, down: int)
{
	(p0, p1) := phys(a0, a1, n, rev);
	lanessub(k, ptr, names, p0, p1, tgap, down);
}

# a subgrid of a row of lanes, in lanes a0..a1: its rows theirs, its
# width its content's there, its items' percentage heights of theirs
lanessubw(k: ref Box, ptr: array of ref Track, pos: array of int, names: array of list of string, a0, a1, n, rev, tgap, cw: int)
{
	lanessubp(k, ptr, names, a0, a1, n, rev, tgap, 0);
	(p0, p1) := phys(a0, a1, n, rev);
	(opcth, opb, opv) := (pcth, pcthbox, pcthval);
	pcth = max(0, areaw(ptr, pos, p0, p1, tgap) - k.mt - k.mb - vextra(k));
	(pcthbox, pcthval) = (k, pcth);
	k.w = lanesw(k, cw);
	(pcth, pcthbox, pcthval) = (opcth, opb, opv);
}

phys(a0, a1, n, rev: int): (int, int)
{
	if(rev)
		return (n - a1, n - a0);
	return (a0, a1);
}

minext(e, v: int): int
{
	if(e < 0 || v < e)
		return v;
	return e;
}

# the nearest position where an item of size o fits across lanes
# a0..a1-1: beyond everything in them, or, packing densely, in a gap
# they all have room in
fitsat(a0, a1, o: int, run: array of int, gaps: array of list of ref Gap, dense: int): int
{
	best := -1;
	for(t := a0; t < a1; t++) {
		if(lanesfit(run[t], a0, a1, o, run, gaps, dense) && (best < 0 || run[t] < best))
			best = run[t];
		if(dense)
			for(gl := gaps[t]; gl != nil; gl = tl gl) {
				gp := hd gl;
				if(gp.a < best || best < 0)
					if(lanesfit(gp.a, a0, a1, o, run, gaps, dense))
						best = gp.a;
			}
	}
	return best;
}

lanesfit(y, a0, a1, o: int, run: array of int, gaps: array of list of ref Gap, dense: int): int
{
	for(t := a0; t < a1; t++) {
		if(y >= run[t])
			continue;
		ok := 0;
		if(dense)
			for(gl := gaps[t]; gl != nil && !ok; gl = tl gl) {
				gp := hd gl;
				if(gp.a <= y && y + o <= gp.e)
					ok = 1;
			}
		if(!ok)
			return 0;
	}
	return 1;
}

# the inline size a grid lanes container needs: lanes running down add
# up its columns, each as wide as anything that might land in it; lanes
# running across stack the items along the inline axis
# an item's contribution to the columns c0..c1-1 it spans: less the
# fixed ones, spread over the others
subgridkids(b: ref Box): int
{
	for(i := 0; i < len b.kids; i++)
		if(issubgrid(b.kids[i], 1) || issubgrid(b.kids[i], 0))
			return 1;
	return 0;
}

anyfr(cols: array of ref Track, c0, c1: int): int
{
	for(c := c0; c < c1; c++)
		if(cols[c].hi.kind == Tfr)
			return 1;
	return 0;
}

# fr tracks under a max-content constraint: each as many of the fr that
# the tracks and the items spanning them need (Grid §12.7.1, the free
# space indefinite): a track's own size over its factor (no less than
# one), an item's contribution less the other tracks it spans over the
# factors (cols-001-fr: 6ch over four lanes is 9.6px an fr, not 12)
lanesfr(cols: array of ref Track, cmx: array of int, spans: list of (int, int, int), gap: int)
{
	fr := 0.0;
	for(c := 0; c < len cols; c++)
		if(cols[c].hi.kind == Tfr) {
			f := cols[c].hi.v;
			if(f < 1.0)
				f = 1.0;
			fr = rmax(fr, real cmx[c] / f);
		}
	for(; spans != nil; spans = tl spans) {
		(c0, c1, kmx) := hd spans;
		rmx := kmx - gap * (c1 - c0 - 1);
		f := 0.0;
		for(c = c0; c < c1; c++)
			if(cols[c].hi.kind == Tfr)
				f += cols[c].hi.v;
			else if(cols[c].lo.kind == Tfixed && cols[c].hi.kind == Tfixed)
				rmx -= int cols[c].hi.v;
			else
				rmx -= cmx[c];
		if(f < 1.0)
			f = 1.0;
		fr = rmax(fr, real rmx / f);
	}
	for(c = 0; c < len cols; c++)
		if(cols[c].hi.kind == Tfr) {
			x := int math->ceil(fr * cols[c].hi.v - 0.01);
			if(cols[c].hi.v < 1.0)
				cmx[c] = x;	# a fraction of an fr, less than what is in it (flex-sizing-rows-indefinite-height)
			else
				cmx[c] = max(cmx[c], x);
		}
}

spreadspan(cols: array of ref Track, cmn, cmx: array of int, c0, c1, kmn, kmx, gap: int)
{
	taken := gap * (c1 - c0 - 1);
	nvar := 0;
	for(c := c0; c < c1; c++)
		if(cols[c].lo.kind == Tfixed && cols[c].hi.kind == Tfixed)
			taken += int cols[c].hi.v;
		else
			nvar++;
	if(nvar == 0)
		return;
	# shares that add up to the whole: the first get the odd pixels
	rmn := (kmn - taken) % nvar;
	rmx := (kmx - taken) % nvar;
	smn := (kmn - taken) / nvar;
	smx := (kmx - taken) / nvar;
	for(c = c0; c < c1; c++) {
		if(cols[c].lo.kind == Tfixed && cols[c].hi.kind == Tfixed)
			continue;
		m := smn;
		if(rmn > 0) {
			m++;
			rmn--;
		}
		x := smx;
		if(rmx > 0) {
			x++;
			rmx--;
		}
		if(m > cmn[c])
			cmn[c] = m;
		if(x > cmx[c])
			cmx[c] = x;
	}
}

# items spanning several intrinsic tracks, after the single ones, the
# fewest spanned first (Grid 11.5.3-4): each item's extra space goes
# first to the tracks still free to grow (no item has given them a
# size: an infinite growth limit), and only when there are none to all.
# grid-lanes rows-006-ref: 3ch across a 1ch column and an empty one
# is 9 and 16, not 13 and 12
growspans(cols: array of ref Track, cmn, cmx: array of int, spans: list of (int, int, int, int), gap: int)
{
	if(spans == nil)
		return;
	set := array[len cols] of {* => 0};
	for(c := 0; c < len cols; c++)
		if(cmn[c] > 0 || cmx[c] > 0)
			set[c] = 1;
	a := array[len spans] of (int, int, int, int);
	n := 0;
	for(; spans != nil; spans = tl spans)
		a[n++] = hd spans;
	# back to document order, then a stable sort by span
	for(i := 0; i < n / 2; i++)
		(a[i], a[n - 1 - i]) = (a[n - 1 - i], a[i]);
	for(i = 1; i < n; i++)
		for(j := i; j > 0; j--) {
			(p0, p1, nil, nil) := a[j - 1];
			(q0, q1, nil, nil) := a[j];
			if(p1 - p0 <= q1 - q0)
				break;
			(a[j - 1], a[j]) = (a[j], a[j - 1]);
		}
	for(i = 0; i < n; i++) {
		(c0, c1, kmn, kmx) := a[i];
		taken := gap * (c1 - c0 - 1);
		vt: list of int;
		for(c = c1 - 1; c >= c0; c--)
			if(cols[c].lo.kind == Tfixed && cols[c].hi.kind == Tfixed)
				taken += int cols[c].hi.v;
			else
				vt = c :: vt;
		if(vt == nil)
			continue;
		growfill(cmn, set, vt, kmn - taken);
		# growth limits: an unset one starts at its base size
		cur := array[len cols] of {* => 0};
		for(l := vt; l != nil; l = tl l) {
			c = hd l;
			cur[c] = cmx[c];
			if(!set[c] || cur[c] < cmn[c])
				cur[c] = cmn[c];
		}
		growfill(cur, set, vt, kmx - taken);
		for(l = vt; l != nil; l = tl l) {
			c = hd l;
			cmx[c] = cur[c];
			set[c] = 1;
		}
	}
}

# raise sz over the tracks vt until they sum to need: equally among the
# unset ones, or among all when none is unset
growfill(sz, set: array of int, vt: list of int, need: int)
{
	sum := 0;
	nfree := 0;
	nall := 0;
	for(l := vt; l != nil; l = tl l) {
		sum += sz[hd l];
		nall++;
		if(!set[hd l])
			nfree++;
	}
	extra := need - sum;
	if(extra <= 0)
		return;
	k := nfree;
	if(k == 0)
		k = nall;
	sh := extra / k;
	r := extra % k;
	for(l = vt; l != nil; l = tl l) {
		c := hd l;
		if(nfree > 0 && set[c])
			continue;
		sz[c] += sh;
		if(r > 0) {
			sz[c]++;
			r--;
		}
	}
}

lanesintrinsic(b: ref Box): (int, int)
{
	st := b.st;
	down := lanesdown(b);
	gap := 0;
	if(st.colgap.kind != Style->Lnormal)
		gap = res(st.colgap, 0);
	if(!down) {
		# lanes running across: the stacking range when the items are
		# placed in the rows at their min-content widths, and again at
		# their max-content widths
		rgap := 0;
		if(st.rowgap.kind != Style->Lnormal)
			rgap = res(st.rowgap, 0);
		# an auto-repeat of intrinsic lanes counted at the items'
		# heights, as layout counts them (lanesrep; a size left from
		# another grid was used: row-auto-repeat-auto-011)
		rk := 0;
		for(ri := 0; ri < len b.kids; ri++)
			if(!isabs(b.kids[ri]))
				rk++;
		rmx := array[rk] of int;
		rsp := array[rk] of int;
		rk = 0;
		for(ri = 0; ri < len b.kids; ri++) {
			k := b.kids[ri];
			if(isabs(k))
				continue;
			edges(k, 0);
			rmx[rk] = max(0, specheight(k, -1)) + k.mt + k.mb;
			(ka0, ka1) := gridspan(k.st.rowstart, k.st.rowend, nil, 0, nil, 0);
			rsp[rk] = spanof(ka0, ka1, k.st.rowstart, k.st.rowend);
			rk++;
		}
		hv0 := spech(b, st.height, -1);
		if(hv0 >= 0 && st.height.pct == 0.0)
			hv0 = max(0, hv0 - vextra(b));
		else
			hv0 = 0;
		lanesrep(st.gridrows, hv0, rgap, rmx, rmx, rsp);
		(rows, names) := tracksmin(st.gridrows, 0, rgap, repfloor(b, 0, pcth));
		# a definite height, or a definite maximum with no minimum: as
		# many repetitions as fit it (grid-lanes rows-006)
		if((hv := spech(b, st.height, -1)) >= 0 && st.height.pct == 0.0)
			(rows, names) = tracks(st.gridrows, max(0, hv - vextra(b)), rgap);
		else if(repfloor(b, 0, pcth) < 0 && st.maxheight.kind == Style->Lpx && st.maxheight.pct == 0.0 && (mh := spech(b, st.maxheight, -1)) >= 0)
			(rows, names) = tracks(st.gridrows, max(0, mh - vextra(b)), rgap);
		repsize = 0.0;
		repmin = 0.0;
		replanes = 0;
		if(issubgrid(b, 0)) {
			# a subgrid's lanes are the rows it spans in its parent
			if(b.subrh != nil)
				(rows, names, nil, nil) = subowntracks(b, 0);
			else {
				(a0, a1) := gridspan(st.rowstart, st.rowend, nil, 0, nil, 0);
				rows = growtracks(array[0] of ref Track, spanof(a0, a1, st.rowstart, st.rowend), st.autorows, 0);
				names = nil;
			}
		}
		if(len rows == 0)
			rows = growtracks(rows, 1, st.autorows, 0);
		nk := 0;
		for(i := 0; i < len b.kids; i++)
			if(!isabs(b.kids[i]))
				nk++;
		kmn := array[nk] of int;
		kmx := array[nk] of int;
		ka0 := array[nk] of int;
		kspan := array[nk] of int;
		j := 0;
		for(i = 0; i < len b.kids; i++) {
			k := b.kids[i];
			if(isabs(k))
				continue;
			edges(k, 0);
			(kmn[j], kmx[j]) = contribution(k);
			(a0, a1) := gridspan(k.st.rowstart, k.st.rowend, names, len rows, nil, 0);
			if(a1 > len rows)
				rows = growtracks(rows, a1, st.autorows, 0);
			ka0[j] = a0;
			kspan[j] = spanof(a0, a1, k.st.rowstart, k.st.rowend);
			j++;
		}
		n := len rows;
		rng := array[2] of {* => 0};
		for(pass := 0; pass < 2; pass++) {
			ls := newlanes(n, gap, lanestol(b, 0), st.lanespack);
			ext := array[nk] of {* => -1};
			for(j = 0; j < nk; j++) {
				o := kmn[j];
				if(pass == 1)
					o = kmx[j];
				span := kspan[j];
				if(span > n)
					span = n;
				a0 := ka0[j];
				if(a0 < 0)
					a0 = ls.choose(span, o);
				a1 := a0 + span;
				if(a1 > n)
					a1 = n;
				y := fitsat(a0, a1, o, ls.run, ls.gaps, st.lanespack);
				ls.take(j, a0, a1, y, o, ext);
				if(y + o > rng[pass])
					rng[pass] = y + o;
			}
		}
		return (rng[0], rng[1]);
	}
	# an auto-repeat of intrinsic lanes counted as layout counts them
	# (lanesrep; column-auto-repeat-auto-006)
	rk := 0;
	for(i := 0; i < len b.kids; i++)
		if(!isabs(b.kids[i]))
			rk++;
	rmx := array[rk] of int;
	rmn := array[rk] of int;
	rsp := array[rk] of int;
	rk = 0;
	for(i = 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k))
			continue;
		edges(k, 0);
		(kmin, kmn) := contribution(k);
		(ka0, ka1) := gridspan(k.st.colstart, k.st.colend, nil, 0, nil, 1);
		rsp[rk] = spanof(ka0, ka1, k.st.colstart, k.st.colend);
		rmx[rk] = kmn;
		rmn[rk] = kmin;
		rk++;
	}
	gcols := st.gridcols;
	if(st.subcols && b.subcw == nil && (b.parent == nil || b.parent.kind != Kgrid))
		gcols = nil;	# subgrid in no grid: none, its names too (laylanes)
	lanesrep(gcols, 0, gap, rmx, rmn, rsp);
	(cols, names) := tracksmin(gcols, 0, gap, repfloor(b, 1, pcth));
	if(repfloor(b, 1, pcth) < 0 && (st.maxwidth.kind == Style->Lpx || st.maxwidth.kind == Style->Lcalc) && (mc := specw(b, st.maxwidth, -1) - hextra(b)) >= 0)
		(cols, names) = tracks(gcols, mc, gap);	# a definite maximum: as many repetitions as fit it (Grid §7.2.3.2; grid-lanes cols-006)
	repsize = 0.0;
	repmin = 0.0;
	replanes = 0;
	if(len cols == 0)
		cols = growtracks(cols, 1, st.autocols, 0);
	n := len cols;
	cmn := array[n] of {* => 0};
	cmx := array[n] of {* => 0};
	frspans: list of (int, int, int);
	fmn := array[n] of {* => 0};	# spans over fr lanes: min-content alone
	for(i = 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k))
			continue;
		edges(k, 0);
		(kmn, kmx) := contribution(k);
		(a0, a1) := gridspan(k.st.colstart, k.st.colend, names, n, nil, 1);
		span := spanof(a0, a1, k.st.colstart, k.st.colend);
		if(span > n)
			span = n;
		# wherever it may land: a spanning item's contribution, less
		# the fixed lanes it spans, is spread over the others
		for(t := 0; t + span <= n; t++) {
			if(a0 >= 0 && t != a0)
				continue;
			if(!issubgrid(k, 1)) {
				if(span > 1 && anyfr(cols, t, t + span)) {	# sized by the fr it needs (Grid §12.7.1)
					spreadspan(cols, fmn, cmx, t, t + span, kmn, 0, gap);
					frspans = (t, t + span, kmx) :: frspans;
					continue;
				}
				spreadspan(cols, cmn, cmx, t, t + span, kmn, kmx, gap);
				continue;
			}
			# a subgrid stands aside for its items, and its gutters
			# wider than the lanes' are margins on the items beside
			# them, empty or not (Grid 2 §9.3, as a grid's; nested
			# ones too: column-subgrid-grid-gap-012 to -015)
			# auto-placed, its largest contribution to a lane goes to
			# every lane, as it could land in any (Grid 3 §5;
			# column-subgrid-grid-gap-015's note)
			(smn, smx) := (cmn, cmx);
			if(a0 < 0) {
				smn = array[n] of {* => 0};
				smx = array[n] of {* => 0};
			}
			sg := ref Gi(k, 0, 1, t, t + span, 0, 0, 0, 0);
			for(sl := subitems(k, sg, 1, gap); sl != nil; sl = tl sl) {
				v := hd sl;
				if(isabs(v.box))
					continue;
				(vmn, vmx) := (0, 0);
				if(!v.empty) {
					edges(v.box, 0);
					(opcth, osb, osh) := (pcth, stretchbox, stretchbh);
					if(v.box.orth != nil && (ra := subrowh(v.box, b)) >= 0)
						subrowstretch(v.box, ra);
					(vmn, vmx) = contribution(v.box);
					(pcth, stretchbox, stretchbh) = (opcth, osb, osh);
				}
				spreadspan(cols, smn, smx, v.c0, v.c1, vmn + v.extra, vmx + v.extra, gap);
			}
			if(a0 < 0) {
				(bmn, bmx) := (0, 0);
				for(j := 0; j < n; j++)
					if(!fixedtrack(cols[j])) {	# (a fixed lane's size is its own: column-subgrid-grid-gap-004)
						bmn = max(bmn, smn[j]);
						bmx = max(bmx, smx[j]);
					}
				for(j = 0; j < n; j++) {
					cmn[j] = max(cmn[j], bmn);
					cmx[j] = max(cmx[j], bmx);
				}
				# (and the next start: its edges may fall in lanes
				# that are not fixed where these were:
				# column-subgrid-extra-margin-004)
			}
		}
	}
	if(anyfr(cols, 0, n))
		lanesfr(cols, cmx, frspans, gap);
	wmn := gap * (n - 1);
	wmx := wmn;
	for(i = 0; i < n; i++)
		if(cols[i].lo.kind == Tfixed && cols[i].hi.kind == Tfixed) {
			wmn += int cols[i].hi.v;
			wmx += int cols[i].hi.v;
		} else {
			# a max-content minimum is its items' max-content
			# under a min-content constraint too (cols-003-mix1)
			mn := cmn[i];
			if(cols[i].lo.kind == Tmax)
				mn = max(mn, cmx[i]);
			wmn += max(mn, fmn[i]);
			wmx += max(cmx[i], mn);
		}
	return (wmn, wmx);
}

fixedtrack(t: ref Track): int
{
	return t.lo.kind == Tfixed && t.hi.kind == Tfixed;
}

Occ: adt {
	rows:	array of array of byte;
	ncols:	int;
	free:	fn(o: self ref Occ, r0, r1, c0, c1: int): int;
	mark:	fn(o: self ref Occ, r0, r1, c0, c1: int);
};

Occ.free(o: self ref Occ, r0, r1, c0, c1: int): int
{
	for(r := r0; r < r1 && r < len o.rows; r++)
		for(c := c0; c < c1; c++)
			if(c < len o.rows[r] && o.rows[r][c] != byte 0)
				return 0;
	return 1;
}

Occ.mark(o: self ref Occ, r0, r1, c0, c1: int)
{
	if(r1 > len o.rows) {
		a := array[r1] of array of byte;
		a[0:] = o.rows;
		for(i := len o.rows; i < r1; i++)
			a[i] = array[0] of byte;
		o.rows = a;
	}
	for(r := r0; r < r1; r++) {
		if(c1 > len o.rows[r]) {
			a := array[c1] of {* => byte 0};
			a[0:] = o.rows[r];
			o.rows[r] = a;
		}
		for(c := c0; c < c1; c++)
			o.rows[r][c] = byte 1;
	}
}

# lines (start, end) for one axis; (-1, -1) when automatic
gridspan(s, e: Style->Gline, names: array of list of string, ntracks: int, ars: list of (string, int, int, int, int), cols: int): (int, int)
{
	a := lineof(s, names, ntracks, 0);
	b := lineof(e, names, ntracks, 1);
	# a name that is an area names its edge lines
	if(s.name != nil && isauto(a))
		for(l := ars; l != nil; l = tl l) {
			(an, r0, nil, c0, nil) := hd l;
			if(an == s.name) {
				a = r0;
				if(cols)
					a = c0;
			}
		}
	if(e.name != nil && isauto(b))
		for(m := ars; m != nil; m = tl m) {
			(an, nil, r1, nil, c1) := hd m;
			if(an == e.name) {
				b = r1;
				if(cols)
					b = c1;
			}
		}
	if(!isauto(a) && !isauto(b)) {
		if(b < a)
			(a, b) = (b, a);
		if(b == a)
			b = a + 1;
		return (a, b);
	}
	if(!isauto(a)) {
		n := 1;
		if(e.span)
			n = clampspan(e.span);
		if(e.span && e.name != nil) {
			y := namedspan(names, a, e.name, n, 1, ntracks);
			if(y <= a)
				y = a + 1;
			return (a, y);
		}
		return (a, a + n);
	}
	if(!isauto(b)) {
		n := 1;
		if(s.span)
			n = clampspan(s.span);
		if(s.span && s.name != nil) {
			x := namedspan(names, b, s.name, n, -1, ntracks);
			if(x >= b) {
				x = b - 1;
				if(x < 0 && !gridraw)
					return (0, 1);
			}
			return (x, b);
		}
		if(b - n < 0 && !gridraw)
			return (0, n);
		return (b - n, b);
	}
	if(gridraw)
		return (AUTO, AUTO);
	return (-1, -1);
}

# a grid with no column template whose columns are still not one
# auto column: grid-auto-columns sizes them, or an item is placed
# past the first line (subgrid repeat-auto-fill-001)
implicitcols(b: ref Box): int
{
	if(b.st.autocols != nil)
		return 1;
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k))
			continue;
		(c0, c1) := gridspan(k.st.colstart, k.st.colend, nil, 0, nil, 1);
		if(c0 > 0 || c1 > 1 || spanof(c0, c1, k.st.colstart, k.st.colend) > 1)
			return 1;
	}
	return 0;
}

spanof(a0, a1: int, s, e: Style->Gline): int
{
	if(a0 >= 0)
		return a1 - a0;
	n := 1;
	if(s.span)
		n = s.span;
	if(e.span)
		n = e.span;
	return clampspan(n);
}

# A grid has at most this many lines in an axis (as in other engines):
# a style sheet's "grid-column: 2000000000" or "repeat(1e9, 1px)" must
# not be an allocation.
MAXTRACKS: con 10000;

clampspan(n: int): int
{
	if(n < 1)
		return 1;
	if(n > MAXTRACKS)
		return MAXTRACKS;
	return n;
}

# make tracks n long, the new ones from the implicit track sizes
# n implicit tracks before t: grid-auto-columns (or -rows) taken
# backwards from its last (Grid 2 §7.6)
leadtracks(t: array of ref Track, n: int, auto: array of ref Tok, avail: int): array of ref Track
{
	(at, nil) := tracks(auto, avail, 0);
	r := array[n + len t] of ref Track;
	r[n:] = t;
	for(i := 0; i < n; i++) {
		if(len at > 0)
			r[n-1-i] = ref *at[len at - 1 - i % len at];
		else
			r[n-1-i] = ref Track(Tsz(Tauto, 0.0), Tsz(Tauto, 0.0), 0.0, 0.0, 0, 0, 0);
	}
	return r;
}

leadnames(a: array of list of string, n: int): array of list of string
{
	r := array[n + len a] of list of string;
	r[n:] = a;
	return r;
}

growtracks(t: array of ref Track, n: int, auto: array of ref Tok, avail: int): array of ref Track
{
	if(n <= len t)
		return t;
	(at, nil) := tracks(auto, avail, 0);
	r := array[n] of ref Track;
	r[0:] = t;
	for(i := len t; i < n; i++) {
		if(len at > 0)
			r[i] = ref *at[(i - len t) % len at];
		else
			r[i] = ref Track(Tsz(Tauto, 0.0), Tsz(Tauto, 0.0), 0.0, 0.0, 0, 0, 0);
	}
	return r;
}

# The track sizing algorithm (§11), much simplified: fixed sizes; content
# sizes from items spanning one track, then spanning items spread over
# the intrinsic tracks they cross; leftover space to fr tracks, else to
# auto tracks.
# do the tracks a0 to a1 all size their minimum from the items (auto)?
autolo(t: array of ref Track, a0, a1: int): int
{
	for(j := a0; j < a1 && j < len t; j++)
		if(t[j].lo.kind != Tauto)
			return 0;
	return 1;
}

# whether a track spanned has an auto minimum: an item's automatic
# minimum size counts only then (Grid 2 §6.6)
anyautolo(t: array of ref Track, a0, a1: int): int
{
	for(j := a0; j < a1 && j < len t; j++)
		if(t[j].lo.kind == Tauto)
			return 1;
	return 0;
}

# whether every track spanned has an auto minimum and a fixed maximum:
# an item's max-content then raises no growth limit, and its minimum
# contribution alone sizes them (grid-intrinsic-track-sizes-min-size-001)
autofixed(t: array of ref Track, a0, a1: int): int
{
	for(j := a0; j < a1 && j < len t; j++)
		if(t[j].lo.kind != Tauto || t[j].hi.kind != Tfixed && t[j].hi.kind != Tpct)
			return 0;
	return 1;
}

# whether a grid's rows are all given, each of an auto minimum and a
# fixed maximum
rowsautofixed(b: ref Box): int
{
	if(b.st.gridrows == nil)
		return 0;
	(rt, nil) := tracksmin(b.st.gridrows, 0, 0, 0);
	return len rt > 0 && autofixed(rt, 0, len rt);
}

# whether a track spanned has a min-content or max-content minimum,
# which an item's min-content contribution sizes, not its automatic
# minimum
contentlo(t: array of ref Track, a0, a1: int): int
{
	for(j := a0; j < a1 && j < len t; j++)
		if(t[j].lo.kind == Tmin || t[j].lo.kind == Tmax)
			return 1;
	return 0;
}

# the rows while the columns are sized: an item's percentage heights
# resolve against the rows it spans where each has a definite maximum
# (Grid 2 §11.1 step 1; aspect-ratio-001, grid-item-inline-contribution-001)
sizerows: array of ref Track;
sizerowsh := -1;
sizerowsgap := 0;

# a replaced grid item stretched to its row area (align-self: stretch
# written out; normal is start for one with a ratio) has its height
# from the area while the columns are measured, and its width from that
# through its ratio (aspect-ratio-004)
stretchbox: ref Box;
stretchbh := -1;

# a grid item that is a grid, stretched in its rows: definite there,
# so its own rows of flexible size are (standalone-axis-size-011)
gridstretchgrid(b, k: ref Box): int
{
	if(k.kind != Kgrid || k.st.height.kind != Style->Lauto || k.st.aspect > 0.0 || k.st.mt.kind == Style->Lauto || k.st.mb.kind == Style->Lauto)
		return 0;
	al := k.st.alignself;
	if(al == Style->ALauto)
		al = b.st.alignitems;
	return al == Style->ALstretch || al == Style->ALnormal;
}

gridstretchy(b, k: ref Box): int
{
	al := k.st.alignself;
	if(al == Style->ALauto)
		al = b.st.alignitems;
	return k.kind == Kreplaced && (al == Style->ALstretch || al == Style->ALnormal && k.orth != nil) && k.st.height.kind == Style->Lauto &&
		k.st.mt.kind != Style->Lauto && k.st.mb.kind != Style->Lauto;
}

# raise the growth limits of the tracks a0..a1-1 with an intrinsic
# maximum (an auto or max-content one, if maxc) until they hold
# c: what they lack shared equally, an infinite limit counted as its
# base size
spanlimits(t: array of ref Track, a0, a1, gap, c, maxc: int, incl: array of real, ig: array of int)
{
	sum := real (gap * (a1 - a0 - 1));
	m := 0;
	for(j := a0; j < a1 && j < len t; j++) {
		tr := t[j];
		if(tr.limit > tr.base)
			sum += tr.limit;
		else
			sum += tr.base;	# an infinite limit, or one under the base, counts as the base
		case tr.hi.kind {
		Tauto or Tmax or Tfit =>
			m++;
		Tmin =>
			if(!maxc)
				m++;
		}
	}
	need := real c - sum;
	if(need <= 0.0 || m == 0)
		return;
	# shared equally, a track frozen as it reaches its limit (its
	# fit-content() argument, or none), then what is left among those
	# with no such limit, or all of them (§12.5.1 "distribute extra
	# space"; grid-template-columns-fit-content-001)
	na := a1;
	if(na > len t)
		na = len t;
	inc := array[na] of {* => 0.0};
	room := array[na] of {* => -1.0};
	aff := array[na] of {* => 0};
	for(j = a0; j < na; j++) {
		k := t[j].hi.kind;
		if(k == Tauto || k == Tmax || k == Tfit || k == Tmin && !maxc) {
			aff[j] = 1;
			# a finite growth limit is its own limit, unless it was
			# infinite before the min-content step (infinitely growable)
			inf := t[j].limit < 0.0 || ig != nil && ig[j];
			if(!inf)
				room[j] = 0.0;
			else if(k == Tfit) {
				cur := t[j].base;
				if(t[j].limit > cur)
					cur = t[j].limit;
				room[j] = t[j].hi.v - cur;
				if(room[j] < 0.0)
					room[j] = 0.0;
			}
		}
	}
	left := need;
	for(iter := 0; left > 0.001 && iter < 64; iter++) {
		nu := 0;
		for(j = a0; j < na; j++)
			if(aff[j] && (room[j] < 0.0 || inc[j] < room[j] - 0.0001))
				nu++;
		if(nu == 0)
			break;
		step := left / real nu;
		for(j = a0; j < na; j++)
			if(aff[j] && room[j] >= 0.0 && inc[j] < room[j] - 0.0001 && room[j] - inc[j] < step)
				step = room[j] - inc[j];
		for(j = a0; j < na; j++)
			if(aff[j] && (room[j] < 0.0 || inc[j] < room[j] - 0.0001)) {
				inc[j] += step;
				left -= step;
			}
	}
	if(left > 0.001) {
		nb := 0;
		for(j = a0; j < na; j++)
			if(aff[j] && t[j].hi.kind != Tfit)
				nb++;
		for(j = a0; j < na; j++)
			if(aff[j] && (nb == 0 || t[j].hi.kind != Tfit)) {
				if(nb == 0)
					inc[j] += left / real m;
				else
					inc[j] += left / real nb;
			}
	}
	for(j = a0; j < na; j++)
		if(aff[j] && inc[j] > incl[j])
			incl[j] = inc[j];
}

# the second sizing of the columns (Grid 2 §11.1 step 3): each item's
# area height once the rows are sized, and its own height where it is
# stretched to it, which its percentages then resolve against
seconds: list of (ref Box, int, int);

secondfor(k: ref Box): (int, int)
{
	for(l := seconds; l != nil; l = tl l) {
		(b, h, v) := hd l;
		if(b == k)
			return (h, v);
	}
	return (-1, -1);
}

# an item's area height and its stretched content height (-1 if not stretched)
secondh(b, k: ref Box, ah: int): (int, int)
{
	if(k.kind != Kreplaced && k.st.height.kind == Style->Lauto && selfalign(k, b) == Style->ALstretch &&
	   k.st.mt.kind != Style->Lauto && k.st.mb.kind != Style->Lauto && k.st.aspect <= 0.0) {
		v := ah - k.mt - k.mb - vextra(k);
		if(v < 0)
			v = 0;
		return (ah, v);
	}
	return (ah, -1);
}

# do the columns change with the rows sized?  Only an item in an
# intrinsically sized column, measured as the columns were and again
intrinsiccol(t: array of ref Track, c0, c1: int): int
{
	for(j := c0; j < c1 && j < len t; j++)
		if(t[j].lo.kind != Tfixed || t[j].hi.kind != Tfixed && t[j].hi.kind != Tfr)
			return 1;
	return 0;
}

rowarea(r0, r1: int): int
{
	if(sizerows == nil || r0 < 0 || r1 > len sizerows || r1 <= r0)
		return -1;
	h := 0.0;
	for(j := r0; j < r1; j++) {
		tr := sizerows[j];
		case tr.hi.kind {
		Tfixed =>
			h += tr.hi.v;
		Tpct =>
			if(sizerowsh < 0)
				return -1;
			h += tr.hi.v * real sizerowsh / 100.0;
		* =>
			return -1;
		}
	}
	return int h + sizerowsgap * (r1 - r0 - 1);
}

# measuring a grid: the height of the rows an item k is placed in, by
# its own row lines or, auto-placed, the row auto (counting from 0)
# names, where they are definite; -1 otherwise
# a column subgrid's orthogonal item, its rows a grid's below the
# lanes or grid sizing it: its lines across its row
# (column-subgrid-with-row-standalone-axis-size-003)
subrowstretch(k: ref Box, ra: int)
{
	pcth = ra;
	al := k.st.alignself;
	if(al == Style->ALauto && k.parent != nil)
		al = k.parent.st.alignitems;
	if(al == Style->ALnormal || al == Style->ALstretch)
		(stretchbox, stretchbh) = (k, ra - k.mt - k.mb);
}

inflowkids(b: ref Box): int
{
	n := 0;
	for(i := 0; i < len b.kids; i++)
		if(!isabs(b.kids[i]))
			n++;
	return n;
}

# the height of the row an item of nested subgrids is in, where the
# subgrids each take one row of a grid below top with definite rows,
# or -1
subrowh(k, top: ref Box): int
{
	c := k;
	for(p := k.parent; p != nil && p != top && p.kind == Kgrid; p = p.parent) {
		if(!issubgrid(p, 0)) {
			# auto-placed alone, in its first row
			auto := -1;
			if(inflowkids(p) == 1)
				auto = 0;
			h := definiteh(p);
			if(h < 0 && (q := p.parent) != nil && q != top && q.kind == Kgrid && !issubgrid(q, 0) && gridstretchgrid(q, p)) {
				# a grid stretched in its parent's row: as tall
				# (column-subgrid-with-row-standalone-axis-size-007)
				qa := -1;
				if(inflowkids(q) == 1)
					qa = 0;
				if((h = kidrowareah(q, p, qa, definiteh(q))) >= 0)
					h -= p.mt + p.mb + vextra(p);
			}
			return kidrowareah(p, c, auto, h);
		}
		(r0, r1) := gridspan(p.st.rowstart, p.st.rowend, nil, 0, nil, 0);
		if(spanof(r0, r1, p.st.rowstart, p.st.rowend) != 1)
			return -1;
		c = p;
	}
	return -1;
}

kidrowarea(b, k: ref Box, auto: int): int
{
	return kidrowareah(b, k, auto, definiteh(b));
}

kidrowareah(b, k: ref Box, auto, h: int): int
{
	if(b.kind == Kgrid && issubgrid(b, 0) && h >= 0) {
		# a subgrid in one of its parent's rows: each of its items
		# in that row, as tall as it is (standalone-axis-size-013)
		(r0, r1) := gridspan(b.st.rowstart, b.st.rowend, nil, 0, nil, 0);
		if(spanof(r0, r1, b.st.rowstart, b.st.rowend) == 1)
			return h;
		return -1;
	}
	if(b.kind != Kgrid || b.st.gridrows == nil || issubgrid(b, 0))
		return -1;
	gap := 0;
	if(b.st.rowgap.kind != Style->Lnormal)
		gap = res(b.st.rowgap, 0);
	(rows, names) := tracks(b.st.gridrows, h, gap);
	(r0, r1) := gridspan(k.st.rowstart, k.st.rowend, names, len rows, nil, 0);
	fr := frrows(rows, h, gap);
	if(r0 < 0) {
		if(auto < 0) {
			# auto-placed, its row not known: rows all alike, any
			# (standalone-axis-size-011: repeat(4, 1fr))
			sp := spanof(-1, -1, k.st.rowstart, k.st.rowend);
			if(fr == nil || sp > len rows)
				return -1;
			a := frarea(fr, 0, sp, gap);
			for(j := 1; j + sp <= len rows; j++)
				if(frarea(fr, j, j + sp, gap) != a)
					return -1;
			return a;
		}
		r0 = auto;
		r1 = r0 + spanof(-1, -1, k.st.rowstart, k.st.rowend);
	}
	(orows, orowsh, orowsgap) := (sizerows, sizerowsh, sizerowsgap);
	(sizerows, sizerowsh, sizerowsgap) = (rows, h, gap);
	a := rowarea(r0, r1);
	(sizerows, sizerowsh, sizerowsgap) = (orows, orowsh, orowsgap);
	if(a < 0 && fr != nil && r0 >= 0 && r1 <= len rows && r1 > r0)
		a = frarea(fr, r0, r1, gap);
	return a;
}

# rows of fixed and flexible sizes alone in a definite height h: the
# size of each, the flexible ones sharing what the fixed leave (§12.7,
# no content to hold one open); nil if any is otherwise
frrows(rows: array of ref Track, h, gap: int): array of real
{
	if(h < 0 || len rows == 0)
		return nil;
	left := real (h - gap * (len rows - 1));
	sfr := 0.0;
	for(j := 0; j < len rows; j++) {
		tr := rows[j];
		case tr.hi.kind {
		Tfixed =>
			if(tr.lo.kind != Tfixed)
				return nil;
			left -= tr.hi.v;
		Tfr =>
			if(tr.lo.kind != Tauto && !(tr.lo.kind == Tfixed && tr.lo.v == 0.0))
				return nil;
			sfr += tr.hi.v;
		* =>
			return nil;
		}
	}
	if(sfr > 0.0 && sfr < 1.0)
		sfr = 1.0;	# (factors below 1 take their share of the space alone)
	a := array[len rows] of real;
	for(j = 0; j < len rows; j++)
		if(rows[j].hi.kind == Tfixed)
			a[j] = rows[j].hi.v;
		else if(left > 0.0)
			a[j] = left * rows[j].hi.v / sfr;
		else
			a[j] = 0.0;
	return a;
}

frarea(fr: array of real, r0, r1, gap: int): int
{
	h := 0.0;
	for(j := r0; j < r1; j++)
		h += fr[j];
	return int h + gap * (r1 - r0 - 1);
}

sizetracks(t: array of ref Track, items: array of ref Gi, cols: int, avail, gap: int, b: ref Box)
{
	n := len t;
	if(n == 0)
		return;
	for(i := 0; i < n; i++) {
		tr := t[i];
		tr.base = 0.0;
		tr.limit = -1.0;
		# a percentage of an indefinite size is auto (Grid §7.2.3)
		if(avail < 0 && tr.lo.kind == Tpct)
			tr.lo = Tsz(Tauto, 0.0);
		if(avail < 0 && tr.hi.kind == Tpct && tr.fc)
			tr.hi = Tsz(Tmax, 0.0);	# fit-content(): minmax(auto, max-content) (grid-fit-content-indefinite-percentage-not-stretched-001)
		else if(avail < 0 && tr.hi.kind == Tpct)
			tr.hi = Tsz(Tauto, 0.0);
		else if(tr.hi.kind == Tpct && tr.fc)
			tr.hi = Tsz(Tfit, tr.hi.v * real avail / 100.0);	# max-content no wider than the percentage (grid-template-columns-fit-content-001)
		case tr.lo.kind {
		Tfixed => tr.base = tr.lo.v;
		Tpct => tr.base = tr.lo.v * real avail / 100.0;
		}
		case tr.hi.kind {
		Tfixed => tr.limit = tr.hi.v;
		Tpct => tr.limit = tr.hi.v * real avail / 100.0;
		}
		if(tr.limit >= 0.0 && tr.limit < tr.base)
			tr.limit = tr.base;
	}
	# content contributions: single-span items, then spanning ones by
	# span, each group's increases planned against the same bases and
	# the largest taken (§12.5.1)
	maxspan := 1;
	for(i = 0; i < len items; i++) {
		g := items[i];
		ns := g.c1 - g.c0;
		if(!cols)
			ns = g.r1 - g.r0;
		if(ns > maxspan)
			maxspan = ns;
	}
	if(maxspan > n)
		maxspan = n;
	inc := array[n] of real;
	spans: list of (int, int, int, int);
	frsp: list of (int, int, real);	# items spanning flexible tracks: their minimums
	maxdef: list of (int, int, real);	# spanning items' max-content contributions to max-content minimums
	for(pass := 1; pass <= maxspan; pass++) {
		for(q := 0; q < n; q++)
			inc[q] = 0.0;
		for(i = 0; i < len items; i++) {
			g := items[i];
			a0 := g.c0;
			a1 := g.c1;
			if(!cols) {
				a0 = g.r0;
				a1 = g.r1;
			}
			nspan := a1 - a0;
			if(nspan != pass && !(pass == maxspan && nspan > maxspan))
				continue;
			k := g.box;
			mn, mx: int;
			mcd := 0;	# a spanning item's min-content contribution over its minimum one, for the growth limits
			mnf := 0.0;	# rows: the fraction the contribution was rounded by
			if(g.empty)
				mn = mx = 0;
			else if(cols) {
				opcth := pcth;
				(osb, osh) := (stretchbox, stretchbh);
				opb := pcthbox;
				opv := pcthval;
				(sh, sv) := secondfor(k);
				if(sh >= 0) {
					pcth = sh;
					if(sv >= 0) {
						pcthbox = k;
						pcthval = sv;
					}
				} else if((ra := rowarea(g.r0, g.r1)) >= 0) {
					pcth = ra;
					if(gridstretchy(b, k))
						(stretchbox, stretchbh) = (k, ra - k.mt - k.mb);
				} else if(k.orth != nil && k.parent != b && (ra = subrowh(k, b)) >= 0)
					subrowstretch(k, ra);
				(mn, mx) = contribution(k);
				pcth = opcth;
				pcthbox = opb;
				pcthval = opv;
				(stretchbox, stretchbh) = (osb, osh);
				if(k.st.minwidth.kind == Style->Lauto && isscroller(k) && !contentlo(t, a0, a1))
					mn = mgs(k) + hextra(k);	# auto minimums: a scroll container's is zero, whatever else it spans (§6.6; MDN's homepage mandala held the hero's column to its 560px; JSTOR's hero, spanning its margins, its 35000px slides)
				else if((k.st.minwidth.kind == Style->Lpx || k.st.minwidth.kind == Style->Lcalc) &&
				   (k.st.width.kind == Style->Lauto || k.st.width.kind == Style->Lpx && k.st.width.pct != 0.0) &&
				   (a1 - a0 == 1 && autolo(t, a0, a1) || autofixed(t, a0, a1) || a1 - a0 > 1 && anyautolo(t, a0, a1) && !contentlo(t, a0, a1) || k.st.minwidth.pct != 0.0 && !contentlo(t, a0, a1)) && !issubgrid(k, cols)) {
					# (a width that is a percentage of the area depends
					# on it: the minimum is the item's min-width there
					# too, a percentage of it zero; grid-item-percentage-sizes-001)
					# an auto minimum track takes the item's minimum
					# contribution: its min-width, where it has one;
					# only min-width: auto is content-based (§6.6).
					# One track only: a spanning item's max-content
					# does not yet raise growth limits here, so a
					# smaller minimum would leave its tracks short.
					# BBC's min-width: 0 story held a 1fr column 124px
					# wide, squeezing the next one by as much
					m := specw(k, k.st.minwidth, -1);
					if(m < hextra(k))
						m = hextra(k);
					if(m + mgs(k) < mn) {
						if(a1 - a0 > 1)
							mcd = mn - (m + mgs(k));	# (spanning: its min-content still raises the growth limits, grid-intrinsic-maximums)
						mn = m + mgs(k);
					}
				}
			} else {
				# its margins' fractions kept: an 18.72px h1 margin
				# either side of 43px is a row of 86, not 85, and what
				# follows it sits where Chromium has it (Rust's reference)
				mnf = real (k.h + k.mt + k.mb) + k.hf + mfrac(k.st.mt, k.mt, k.w) + mfrac(k.st.mb, k.mb, k.w);
				mn = ir(mnf);
				mnf -= real mn;
				mx = mn;
				if(k.orth != nil && (k.st.height.kind == Style->Lauto || k.st.height.pct != 0.0)) {
					# an orthogonal item: its min-content contribution
					# across the rows is its min-content inline size,
					# not its height laid out (grid-lanes rows-003-mix1);
					# spanning rows, its max-content one too
					# (grid-template-rows-fit-content-001)
					(imn, imx) := intrinsic(k.orth);
					m := clampw(k.orth, imn, -1) + k.mt + k.mb;
					if(m < mn)
						mn = m;
					if(nspan > 1) {
						m = clampw(k.orth, imx, -1) + k.mt + k.mb;
						if(m >= mn && m < mx)
							mx = m;
					}
				}
				if(k.kind == Kreplaced && truereplaced(k) && (k.st.height.pct != 0.0 || k.st.maxheight.pct != 0.0) &&
				   nspan == 1 && a0 < n && t[a0].lo.kind == Tauto)
					mn = k.mt + k.mb;	# a replaced box with a percentage height: its automatic minimum, which an auto track's base size takes, is zero (compressible, Sizing 3 §5.2.2); a min-content track still takes its height (replaced-element-016)
				else if(!seethrough(k.st.overflowy) && k.st.minheight.kind == Style->Lauto && k.st.height.kind == Style->Lauto &&
				   nspan == 1 && a0 < n && t[a0].lo.kind == Tauto)
					mn = k.mt + k.mb + vextra(k);	# a scroll container's automatic minimum is zero (§6.6; grid-item-min-size-auto-overflow-001)
				else if(k.st.minheight.kind == Style->Lpx && k.st.minheight.pct != 0.0 &&
				   (k.st.height.kind == Style->Lauto || k.st.height.kind == Style->Lpx && k.st.height.pct != 0.0) &&
				   a0 < n && !contentlo(t, a0, a1) && !issubgrid(k, cols)) {
					# a percentage min-height of the area being sized:
					# the minimum contribution is it resolved against
					# zero (grid-item-percentage-sizes-001)
					m := int k.st.minheight.px;
					if(m < vextra(k))
						m = vextra(k);
					if(m + k.mt + k.mb < mn)
						mn = m + k.mt + k.mb;
				}
			}
			mn += g.extra;
			mx += g.extra;
			if(!cols && !g.empty && g.trail < 0) {
				# a subgrid's narrower gutter after its item: it takes
				# back no more than the item's own size (item-percentage-height-001)
				if(mn < g.extra - g.trail)
					mn = g.extra - g.trail;
				if(mx < g.extra - g.trail)
					mx = g.extra - g.trail;
			}
			if(b.st.margintrim != 0 && !g.empty) {
				# margin-trim: the margins at the grid's edges are not part of the contribution (grid-inline)
				tr := 0;
				if(cols) {
					if(a0 == 0 && b.st.margintrim & 4) tr += k.ml;
					if(a1 == n && b.st.margintrim & 8) tr += k.mr;
				} else {
					if(a0 == 0 && b.st.margintrim & 1) tr += k.mt;
					if(a1 == n && b.st.margintrim & 2) tr += k.mb;
				}
				mn -= tr;
				mx -= tr;
			}
			if(nspan == 1 && a0 < n && t[a0].lo.kind == Tauto && (t[a0].hi.kind == Tfixed || t[a0].hi.kind == Tpct) &&
			   t[a0].limit >= 0.0 && real mn > t[a0].limit && autosized(k, cols) && seethrough(k.st.overflowx) && !g.empty)
			{
				# an automatic minimum is clamped by a definite max track
				# size (§6.6): its content box, its own edges kept
				# (grid-item-minmax-img-002)
				own := k.ml + k.mr + hextra(k);
				if(!cols)
					own = k.mt + k.mb + vextra(k);
				mn = max(int t[a0].limit, own);
			}
			# what the spanned tracks already provide
			have := 0.0;
			nintr := 0;
			hasfr := 0;
			for(j := a0; j < a1 && j < n; j++) {
				have += t[j].base;
				if(t[j].hi.kind == Tfr)
					hasfr = 1;
				if(intrinsiclo(t[j]))
					nintr++;
			}
			have += real (gap * (nspan - 1));
			if(pass >= 2 && hasfr) {
				# an automatic minimum is zero across flexible tracks
				# (§6.6), unless the grid is sized under a min-content
				# constraint, where its limited min-content
				# contribution takes its place (Chromium: cols-003-mix1
				# against cols-001-fr)
				if(cols && b.st.width.kind == Style->Lmin || !cols && b.st.height.kind == Style->Lmin)
					frsp = (a0, a1, real mn + mnf - real (gap * (nspan - 1))) :: frsp;
				continue;	# spanning fr tracks: left to the fr step
			}
			need := real mn + mnf - have;
			if(need > 0.0 && nintr > 0)
				growbases(t, a0, a1, need, 0, pass, inc);
			# max-content minimums: the max-content contribution, shared
			# among those alone (§12.5.1 step 3.3; column-auto-repeat-mixed-intrinsic-001)
			nmax := 0;
			for(j = a0; j < a1 && j < n; j++)
				if(t[j].lo.kind == Tmax)
					nmax++;
			if(nmax > 0 && mx > mn && pass > 1)
				maxdef = (a0, a1, real mx + mnf) :: maxdef;	# after every item's minimum step (§12.5.1: each step for all the items, then the next)
			else if(nmax > 0 && mx > mn) {
				have = real (gap * (nspan - 1));
				for(j = a0; j < a1 && j < n; j++) {
					have += t[j].base;
					if(pass > 1 && t[j].lo.kind != Tmax)
						have += inc[j];
				}
				need = real mx + mnf - have;
				if(need > 0.0)
					growbases(t, a0, a1, need, 1, pass, inc);
			}
			# growth limits for auto and max-content tracks
			if(nspan == 1 && a0 < n) {
				tr := t[a0];
				if(tr.hi.kind == Tauto || tr.hi.kind == Tmax || tr.hi.kind == Tfit) {
					lim := real mx + mnf;
					if(tr.hi.kind == Tfit && lim > tr.hi.v)
						lim = tr.hi.v;	# fit-content: no wider than its argument
					if(tr.limit < lim)
						tr.limit = lim;
				}
				if(tr.hi.kind == Tmin && tr.limit < real mn + mnf)
					tr.limit = real mn + mnf;
			} else if(nspan > 1 && !g.empty) {
				# a spanning item raises the growth limits of the
				# intrinsic maximums it spans: by its min-content
				# contribution all of them, by its max-content the
				# auto and max-content ones (§12.5.1 steps 3.3, 3.5;
				# grid-intrinsic-maximums)
				spans = (a0, a1, mn + mcd, mx) :: spans;
			}
		}
		for(q = 0; q < n; q++)
			t[q].base += inc[q];
		if(maxdef != nil) {
			for(q = 0; q < n; q++)
				inc[q] = 0.0;
			for(; maxdef != nil; maxdef = tl maxdef) {
				(d0, d1, dmx) := hd maxdef;
				have := real (gap * (d1 - d0 - 1));
				for(j := d0; j < d1 && j < n; j++)
					have += t[j].base;
				if(dmx - have > 0.0)
					growbases(t, d0, d1, dmx - have, 1, pass, inc);
			}
			for(q = 0; q < n; q++)
				t[q].base += inc[q];
		}
		# the spanning items' planned increases to the growth limits,
		# the largest any item asks of a track, for the min-content
		# contributions and then the max-content ones
		ig := array[n] of {* => 0};
		for(phase := 0; phase < 2 && spans != nil; phase++) {
			incl := array[n] of {* => 0.0};
			for(sl := spans; sl != nil; sl = tl sl) {
				(s0, s1, smn, smx) := hd sl;
				c := smn;
				if(phase)
					c = smx;
				spanlimits(t, s0, s1, gap, c, phase, incl, ig);
			}
			for(q = 0; q < n; q++)
				if(incl[q] > 0.0) {
					if(phase == 0 && t[q].limit < 0.0)
						ig[q] = 1;
					if(t[q].limit < t[q].base)
						t[q].limit = t[q].base;
					t[q].limit += incl[q];
					if(t[q].hi.kind == Tfit && t[q].limit > t[q].hi.v)
						t[q].limit = t[q].hi.v;
				}
		}
		spans = nil;
	}
	# items spanning flexible tracks: their minimum contributions grow
	# the flexible tracks with intrinsic minimums, in proportion to
	# their factors, the largest increase any item asks of a track
	# taken (§12.5.1 step 4; grid-lanes cols-003-mix1)
	if(frsp != nil) {
		finc := array[n] of {* => 0.0};
		for(; frsp != nil; frsp = tl frsp) {
			(f0, f1, fmn) := hd frsp;
			have := 0.0;
			fs := 0.0;
			nf := 0;
			for(j := f0; j < f1 && j < n; j++) {
				have += t[j].base;
				if(t[j].hi.kind == Tfr && intrinsiclo(t[j])) {
					fs += t[j].hi.v;
					nf++;
				}
			}
			need := fmn - have;
			if(need <= 0.0 || nf != 1)
				continue;	# (Chromium grows a single flexible track alone: an item over 1fr 2fr leaves the fr step to share it)
			for(j = f0; j < f1 && j < n; j++)
				if(t[j].hi.kind == Tfr && intrinsiclo(t[j])) {
					d := need / real nf;
					if(fs > 0.0)
						d = need * t[j].hi.v / fs;
					if(d > finc[j])
						finc[j] = d;
				}
		}
		for(i = 0; i < n; i++)
			t[i].base += finc[i];
	}
	for(i = 0; i < n; i++)
		if(t[i].limit >= 0.0 && t[i].limit < t[i].base)
			t[i].limit = t[i].base;
	# free space
	used := real (gap * ngaps(t));
	for(i = 0; i < n; i++)
		used += t[i].base;
	if(avail < 0) {
		# indefinite: intrinsic tracks grow to their limits; fr as max-content
		for(i = 0; i < n; i++)
			if(t[i].limit > t[i].base)
				t[i].base = t[i].limit;
		frmaxcontent(t, items, cols, gap);
		return;
	}
	free := real avail - used;
	# grow tracks with a finite limit toward it: the free space shared
	# equally, each track frozen as it reaches its limit (§12.6), not in
	# proportion to the room each has (MDN's homepage hero)
	while(free > 0.001) {
		nu := 0;
		step := free;
		for(i = 0; i < n; i++)
			if(t[i].hi.kind != Tfr && t[i].limit > t[i].base + 0.001) {
				nu++;
				if(t[i].limit - t[i].base < step)
					step = t[i].limit - t[i].base;
			}
		if(nu == 0)
			break;
		if(step > free / real nu)
			step = free / real nu;
		for(i = 0; i < n; i++)
			if(t[i].hi.kind != Tfr && t[i].limit > t[i].base + 0.001) {
				t[i].base += step;
				free -= step;
			}
	}
	# fr tracks share what is left (§11.7), never below their base
	sumfr := 0.0;
	for(i = 0; i < n; i++)
		if(t[i].hi.kind == Tfr)
			sumfr += t[i].hi.v;
	if(sumfr > 0.0) {
		left := free;
		for(i = 0; i < n; i++)
			if(t[i].hi.kind == Tfr)
				left += t[i].base;
		inflex := array[n] of {* => 0};
		for(iter := 0; iter < n; iter++) {
			fs := 0.0;
			sp := left;
			for(i = 0; i < n; i++)
				if(t[i].hi.kind == Tfr && !inflex[i])
					fs += t[i].hi.v;
				else if(t[i].hi.kind == Tfr)
					sp -= t[i].base;
			if(fs <= 0.0)
				break;
			unit := sp / maxr(fs, 1.0);
			changed := 0;
			for(i = 0; i < n; i++)
				if(t[i].hi.kind == Tfr && !inflex[i] && unit * t[i].hi.v < t[i].base) {
					inflex[i] = 1;
					changed = 1;
				}
			if(changed)
				continue;
			for(i = 0; i < n; i++)
				if(t[i].hi.kind == Tfr && !inflex[i])
					t[i].base = unit * t[i].hi.v;
			break;
		}
		return;
	}
	# else stretch auto tracks, when the content is to be stretched (§12.8)
	al := b.st.justifycontent;
	if(!cols)
		al = b.st.aligncontent;
	if(free > 0.0 && (al == Style->ALnormal || al == Style->ALstretch)) {
		na := 0;
		for(i = 0; i < n; i++)
			if(t[i].hi.kind == Tauto)
				na++;
		if(na > 0)
			for(i = 0; i < n; i++)
				if(t[i].hi.kind == Tauto)
					t[i].base += free / real na;
	}
}

# Flexible tracks with no definite space to share (an auto-height
# grid's fr rows): an fr is the largest of each such track's base size
# per its flex factor and, for each item that crosses flexible tracks,
# its max-content contribution less the other tracks it spans, per the
# flex factors it crosses (Grid §12.7.1).  BBC's minmax(0, 1fr) row was
# left at 0 and its stories drawn over the row below.
frmaxcontent(t: array of ref Track, items: array of ref Gi, cols, gap: int)
{
	n := len t;
	fr := 0.0;
	anyfr := 0;
	for(i := 0; i < n; i++)
		if(t[i].hi.kind == Tfr) {
			anyfr = 1;
			f := t[i].hi.v;
			if(f > 1.0)
				fr = maxr(fr, t[i].base / f);
			else
				fr = maxr(fr, t[i].base);
		}
	if(!anyfr)
		return;
	for(i = 0; i < len items; i++) {
		g := items[i];
		if(g.empty)
			continue;
		a0 := g.c0;
		a1 := g.c1;
		if(!cols) {
			a0 = g.r0;
			a1 = g.r1;
		}
		flex := 0.0;
		other := 0.0;
		for(j := a0; j < a1 && j < n; j++)
			if(t[j].hi.kind == Tfr)
				flex += t[j].hi.v;
			else
				other += t[j].base;
		if(flex <= 0.0)
			continue;
		other += real (gap * (a1 - a0 - 1));
		k := g.box;
		mx: int;
		if(cols)
			(nil, mx) = contribution(k);
		else
			mx = k.h + k.mt + k.mb;
		mx += g.extra;
		if(flex < 1.0)
			flex = 1.0;
		fr = maxr(fr, (real mx - other) / flex);
	}
	for(i = 0; i < n; i++)
		if(t[i].hi.kind == Tfr && fr * t[i].hi.v > t[i].base)
			t[i].base = fr * t[i].hi.v;
}

# whether an item's size in an axis is automatic (auto, or a
# percentage of a track being sized), so its minimum is content-based
autosized(k: ref Box, cols: int): int
{
	st := k.st;
	sz := st.width;
	mn := st.minwidth;
	if(!cols) {
		sz = st.height;
		mn = st.minheight;
	}
	return (sz.kind == Style->Lauto || sz.kind == Style->Lpx && sz.pct != 0.0) && mn.kind == Style->Lauto;
}

maxr(a, b: real): real
{
	if(a > b)
		return a;
	return b;
}

# An item's extra space given to the base sizes of the tracks it spans
# with intrinsic minimums (max-content ones alone if maxonly): shared
# equally, each no further than its growth limit, then what is left to
# those with an intrinsic maximum, or else all of them (§12.5.1
# "distribute extra space"; column-auto-repeat-minmax-004). Added to the
# bases in the first pass, planned in inc (the largest kept) after it.
growbases(t: array of ref Track, a0, a1: int, need: real, maxonly, pass: int, inc: array of real)
{
	n := len t;
	if(a1 > n)
		a1 = n;
	if(a1 <= a0)
		return;
	sel := array[a1 - a0] of {* => 0};
	add := array[a1 - a0] of {* => 0.0};
	ns := 0;
	for(j := a0; j < a1; j++) {
		k := t[j].lo.kind;
		if(maxonly && k == Tmax || !maxonly && intrinsiclo(t[j])) {
			sel[j - a0] = 1;
			ns++;
		}
	}
	if(ns == 0)
		return;
	# up to the growth limits
	for(;;) {
		nu := 0;
		step := need;
		for(j = a0; j < a1; j++) {
			if(!sel[j - a0])
				continue;
			r := t[j].limit;
			if(r < 0.0) {
				nu++;
				continue;
			}
			r -= t[j].base + add[j - a0];
			if(r > 0.001) {
				nu++;
				if(r < step)
					step = r;
			}
		}
		if(nu == 0 || need <= 0.001)
			break;
		if(step > need / real nu)
			step = need / real nu;
		for(j = a0; j < a1; j++)
			if(sel[j - a0] && (t[j].limit < 0.0 || t[j].limit - t[j].base - add[j - a0] > 0.001)) {
				add[j - a0] += step;
				need -= step;
			}
	}
	# beyond them
	if(need > 0.001) {
		nh := 0;
		for(j = a0; j < a1; j++)
			if(sel[j - a0] && intrinsichi(t[j]))
				nh++;
		for(j = a0; j < a1; j++)
			if(sel[j - a0] && (nh == 0 || intrinsichi(t[j])))
				add[j - a0] += need / real (nh + ns * (nh == 0));
	}
	for(j = a0; j < a1; j++) {
		if(!sel[j - a0])
			continue;
		if(pass == 1)
			t[j].base += add[j - a0];
		else if(add[j - a0] > inc[j])
			inc[j] = add[j - a0];
	}
}

intrinsichi(t: ref Track): int
{
	return t.hi.kind == Tauto || t.hi.kind == Tmin || t.hi.kind == Tmax || t.hi.kind == Tfit;
}

intrinsiclo(t: ref Track): int
{
	return t.lo.kind == Tauto || t.lo.kind == Tmin || t.lo.kind == Tmax;
}

# track start positions, with justify/align-content distribution
trackpos(t: array of ref Track, gap, avail, align: int): array of int
{
	n := len t;
	pos := array[n + 1] of int;
	used := gap * ngaps(t);
	for(i := 0; i < n; i++)
		used += ir(t[i].base);
	free := real (avail - used);
	start := 0.0;
	extra := 0.0;	# (in fractions: rows spaced evenly land where they should, grid-self-baseline-changes-grid-area-size-002)
	nv := 0;	# the tracks that are there: collapsed ones take no share (grid-content-distribution-with-collapsed-tracks-001)
	for(i = 0; i < n; i++)
		if(t[i].fit != 2)
			nv++;
	if(free > 0.0)
		case align {
		Style->ALend or Style->ALright or Style->ALflowend =>
			start = free;
		Style->ALcenter =>
			start = real (int free/2);
		Style->ALbetween =>
			if(nv > 1)
				extra = free / real (nv - 1);
		Style->ALaround =>
			extra = free / real nz1(nv);
			start = extra/2.0;
		Style->ALevenly =>
			extra = free / real (nv + 1);
			start = extra;
		}
	# accumulate in reals and round each edge, so fractional tracks
	# tile without gaps
	p := start;
	any := 0;
	for(i = 0; i < n; i++) {
		pos[i] = ir(p);
		t[i].endp = pos[i];
		if(t[i].fit == 2)
			continue;	# collapsed: nothing, and no gutter
		t[i].endp = ir(p + t[i].base);	# the track's own end: distributed space is not the track's (grid-content-distribution-with-collapsed-tracks-002)
		p += t[i].base + real gap + extra;
		any = 1;
	}
	if(any)
		p -= real gap + extra;
	pos[n] = ir(p);
	return pos;
}

areaw(t: array of ref Track, pos: array of int, a0, a1, gap: int): int
{
	if(a0 < 0 || a1 > len t || a1 <= a0)
		return 0;
	return trackend(t, pos, a1 - 1, gap) - pos[a0];
}

# where track i ends: the next track's start less the gap, so rounded
# tracks meet exactly
lastend(t: array of ref Track, pos: array of int, gap: int): int
{
	if(len t == 0)
		return 0;
	return trackend(t, pos, len t - 1, gap);
}

trackend(t: array of ref Track, pos: array of int, i, gap: int): int
{
	if(t[i].fit == 2) {
		# collapsed: its gutters with it, so it ends where the track
		# before it that is not does (grid-auto-fit-collapsed-out-of-flow-002)
		for(j := i - 1; j >= 0; j--)
			if(t[j].fit != 2)
				return trackend(t, pos, j, gap);
		return pos[i];
	}
	if(t[i].endp > pos[i])
		return t[i].endp;
	if(i + 1 < len t)
		return pos[i+1] - gap;
	return pos[i] + ir(t[i].base);
}

gridw(k: ref Box, aw: int, b: ref Box): int
{
	ks := k.st;
	if(issubgrid(k, 1))	# a subgrid's width is its tracks' (§9.3)
		return aw - k.ml - k.mr;
	# stretched to rows of a definite height: that height is its own
	# while a keyword width is measured (row-explicit-placement-008-ref),
	# or an orthogonal item's auto one (-007-ref)
	(osb, osh) := (stretchbox, stretchbh);
	if(pcth >= 0 && (sizekw(ks.width) || ks.width.kind == Style->Lfit || k.orth != nil && ks.width.kind == Style->Lauto && !isabs(k)) &&
	   ks.height.kind == Style->Lauto && (k.kind != Kreplaced || k.orth != nil) &&
	   ks.mt.kind != Style->Lauto && ks.mb.kind != Style->Lauto) {
		as := ks.alignself;
		if(as == Style->ALauto)
			as = b.st.alignitems;
		if(as == Style->ALstretch || as == Style->ALnormal && !(ks.aspect > 0.0))
			(stretchbox, stretchbh) = (k, pcth - k.mt - k.mb);
	}
	w := gridw0(k, aw, b);
	(stretchbox, stretchbh) = (osb, osh);
	return w;
}

gridw0(k: ref Box, aw: int, b: ref Box): int
{
	ks := k.st;
	w := specw(k, ks.width, aw);
	if(w >= 0)
		return clampw(k, w, aw);
	js := ks.justifyself;
	if(js == Style->ALauto)
		js = b.st.justifyitems;
	if((js == Style->ALstretch || js == Style->ALnormal && (ks.aspect == 0.0 || k.kind != Kreplaced && (ks.height.kind == Style->Lauto || ks.height.pct != 0.0 && pcth < 0))) && ks.ml.kind != Style->Lauto && ks.mr.kind != Style->Lauto && (k.kind != Kreplaced || checkable(k) || k.orth != nil))
		return clampw(k, aw - k.ml - k.mr, aw);	# normal is start for a replaced box with a ratio (Grid 2 §6.2), a non-replaced one's width stretching and its height following (grid-aspect-ratio-038; a percentage of rows of no definite height is auto, grid-aspect-ratio-043); a checkbox or radio stretches as a block does
	if(k.kind == Kreplaced) {
		(rw, nil) := replacedsize(k, aw, -1);
		return clampw(k, rw + hextra(k), aw);
	}
	(mn, mx) := intrinsic(k);
	return clampw(k, fit(mn, mx, aw) - mgs(k), aw);
}

# the height of a box's content (its last line or lowest child), with
# its bottom padding and border, whatever height it was given
contentheight(k: ref Box): int
{
	h := 0;
	if(len k.lines > 0) {
		ln := k.lines[len k.lines - 1];
		h = ln.y + ln.h;
	}
	for(i := 0; i < len k.kids; i++) {
		c := k.kids[i];
		if(c.inl || isabs(c) || c.kind == Ktext)
			continue;
		if(c.y + c.h + c.mb > h)
			h = c.y + c.h + c.mb;
	}
	return h + k.pb + k.bb;
}

# ---- tables (CSS 2.2 §17) ----

Tcell: adt {
	box:	ref Box;
	row:	ref Box;
	r, c:	int;		# first row and column
	rs, cs:	int;		# spans
	base:	int;		# a baseline-aligned cell's baseline from its top edge, once laid out; -1 for others
};

Tgrid: adt {
	rows:	array of ref Box;	# row boxes, in display order
	groups:	array of ref Box;	# each row's group (nil if directly in the table)
	cells:	list of ref Tcell;
	ncols:	int;
	captions:	list of ref Box;
	colw:	array of int;	# widths from <col>/<colgroup>, 0 if none
	colpct:	array of real;	# percentage widths from them, -1 if none
	colhid:	array of int;	# the column is visibility: collapse
	tb:	ref Tb;		# the collapsed borders, if border-collapse: collapse
	sx:	int;		# the horizontal border-spacing
};

# (a text box carries its parent's style, display included: it is never a table part)
isrowgroup(k: ref Box): int
{
	if(k.kind == Ktext)
		return 0;
	case k.st.display {
	Style->Dtablerowgroup or Style->Dtableheadergroup or Style->Dtablefootergroup =>
		return 1;
	}
	return 0;
}

iscolumn(k: ref Box): int
{
	# an image styled as a column is an image still (outline-applies-to-016)
	return k.kind != Ktext && k.kind != Kreplaced && (k.st.display == Style->Dtablecolumn || k.st.display == Style->Dtablecolumngroup);
}

# The table's grid: rows in header, body, footer order; cells with their
# slots, rowspans reserving slots below.
tgrid(d: ref Doc, b: ref Box): ref Tgrid
{
	head, body, foot: list of (ref Box, ref Box);	# (row, group), reversed
	hadhead := 0;
	hadfoot := 0;
	caps: list of ref Box;
	cols: list of ref Box;
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.st.display == Style->Dtablecaption) {
			caps = k :: caps;
			continue;
		}
		if(iscolumn(k)) {
			cols = k :: cols;
			continue;
		}
		if(isrowgroup(k)) {
			if(k.st.visibility == Style->Vcollapse)
				continue;	# a collapsed row group takes no room (CSS 2.2 §17.5.5)
			rl: list of (ref Box, ref Box);
			for(j := 0; j < len k.kids; j++)
				if(k.kids[j].kind == Krow && k.kids[j].st.visibility != Style->Vcollapse)
					rl = (k.kids[j], k) :: rl;
			# the first header group goes first and the first footer
			# group last; any others stay where they are (Tables 3 §2.1)
			d := k.st.display;
			if(d == Style->Dtableheadergroup && head == nil && !hadhead) {
				hadhead = 1;
				for(rr := rev2(rl); rr != nil; rr = tl rr)
					head = hd rr :: head;
			} else if(d == Style->Dtablefootergroup && foot == nil && !hadfoot) {
				hadfoot = 1;
				for(rr := rev2(rl); rr != nil; rr = tl rr)
					foot = hd rr :: foot;
			} else
				for(rr := rev2(rl); rr != nil; rr = tl rr)
					body = hd rr :: body;
		} else if(k.kind == Krow && k.st.visibility != Style->Vcollapse)
			body = (k, nil) :: body;
	}
	all := head;	# (each list is reversed; the final rev2 puts them all in order)
	for(bl := rev2(body); bl != nil; bl = tl bl)
		all = hd bl :: all;
	for(fl := rev2(foot); fl != nil; fl = tl fl)
		all = hd fl :: all;
	all = rev2(all);
	t := ref Tgrid(array[len all] of ref Box, array[len all] of ref Box, nil, 0, rev(caps), nil, nil, nil, nil, 0);
	(t.sx, nil) = tspacing(b);
	i = 0;
	for(; all != nil; all = tl all) {
		(t.rows[i], t.groups[i]) = hd all;
		i++;
	}
	# slots: occupied[r] is a list of taken columns
	taken := array[len t.rows] of list of int;
	for(r := 0; r < len t.rows; r++) {
		row := t.rows[r];
		c := 0;
		for(j := 0; j < len row.kids; j++) {
			cell := row.kids[j];
			if(cell.kind != Kcell && (cell.inl || isoof(cell)))
				continue;
			while(intlist(taken[r], c))
				c++;
			cs := 1;
			rs := 1;
			if(cell.node != 0 && d != nil) {
				cs = spanattr(d.attr(cell.node, "colspan"), 1000);
				rs = spanattr(d.attr(cell.node, "rowspan"), 65534);
				if(d.attr(cell.node, "rowspan") == "0")
					rs = len t.rows - r;	# (to its group's end, below)
			}
			# no further than its row group (HTML §4.9.12.1, collapsed-border-large-rowgroup-002)
			ge := r + 1;
			while(ge < len t.rows && t.groups[ge] == t.groups[r])
				ge++;
			if(r + rs > ge)
				rs = ge - r;
			for(rr := r; rr < r + rs; rr++)
				for(cc := c; cc < c + cs; cc++)
					taken[rr] = cc :: taken[rr];
			t.cells = ref Tcell(cell, row, r, c, rs, cs, -1) :: t.cells;
			c += cs;
			if(c > t.ncols)
				t.ncols = c;
		}
	}
	# column widths from <col> and <colgroup>; a column element with
	# a definite width is a column even with no cells in it, one
	# without is nothing past the cells (col-definite-size-001)
	raw := rev(cols);
	cols = expandcols(raw);
	nc := 0;
	last := 0;
	for(ncl := cols; ncl != nil; ncl = tl ncl) {
		nc += colspan(hd ncl);
		if(colwidth(hd ncl) > 0)
			last = nc;
	}
	if(last > t.ncols)
		t.ncols = last;
	t.colw = array[t.ncols] of {* => 0};
	t.colpct = array[t.ncols] of {* => -1.0};
	t.colhid = array[t.ncols] of {* => 0};
	c := 0;
	for(cl := cols; cl != nil; cl = tl cl) {
		k := hd cl;
		n := 1;
		if(k.node != 0 && d != nil)
			n = spanattr(d.attr(k.node, "span"), 1000);
		w := colwidth(k);
		pc := -1.0;
		if(w < 0) {
			w = 0;
			if(k.st.width.kind == Style->Lpx && k.st.width.px == 0.0)
				pc = k.st.width.pct;
		}
		hid := k.st.visibility == Style->Vcollapse;
		for(m := 0; m < n && c < t.ncols; m++) {
			t.colpct[c] = pc;
			t.colhid[c] = hid;
			t.colw[c++] = w;
		}
	}
	if(b.st.collapse)
		t.tb = collapsed(t, b, raw);
	return t;
}

# a column element's definite width in px: its width or min-width,
# whichever is more (max-width does not apply to columns); -1 for none
colwidth(k: ref Box): int
{
	st := k.st;
	w := -1;
	if(st.width.kind == Style->Lpx && st.width.pct == 0.0)
		w = ir(st.width.px);
	if(st.maxwidth.kind == Style->Lpx && st.maxwidth.pct == 0.0 && w >= 0 && ir(st.maxwidth.px) < w)
		w = ir(st.maxwidth.px);
	if(st.minwidth.kind == Style->Lpx && st.minwidth.pct == 0.0 && ir(st.minwidth.px) > w)
		w = ir(st.minwidth.px);
	return w;
}

# the column boxes in order, a group with columns in it standing for them
expandcols(cols: list of ref Box): list of ref Box
{
	r: list of ref Box;
	for(; cols != nil; cols = tl cols) {
		k := hd cols;
		any := 0;
		if(k.st.display == Style->Dtablecolumngroup)
			for(j := 0; j < len k.kids; j++)
				if(iscolumn(k.kids[j])) {
					r = k.kids[j] :: r;
					any = 1;
				}
		if(!any)
			r = k :: r;
	}
	return rev(r);
}

# ---- the collapsing border model (CSS 2.2 §17.6.2) ----

# The border at each segment of the grid lines is the one that wins
# among the cells, rows, row groups, columns, column groups and the
# table meeting there: hidden beats all, else the widest, else the
# style (double, solid, dashed, dotted, ridge, outset, groove, inset),
# else the nearer origin (cell first), else the leftmost or topmost.
collapsed(t: ref Tgrid, b: ref Box, cols: list of ref Box): ref Tb
{
	n := t.ncols;
	nr := len t.rows;
	tb := ref Tb(n, nr, nil, nil, array[nr*(n+1)] of ref Bd, array[(nr+1)*n] of ref Bd, 0);
	for(i := 0; i < len tb.v; i++)
		tb.v[i] = ref Bd(0, Style->Bnone, 0, 9);
	for(i = 0; i < len tb.h; i++)
		tb.h[i] = ref Bd(0, Style->Bnone, 0, 9);
	# cells first, so that on a full tie the leftmost and topmost wins
	for(cl := t.cells; cl != nil; cl = tl cl) {
		c := hd cl;
		ks := c.box.st;
		for(r := c.r; r < c.r + c.rs && r < nr; r++) {
			fight(tb.v[r*(n+1) + c.c], ks.bl, ks.bsl, bcolor(ks, ks.bcl), 0, 1);
			fight(tb.v[r*(n+1) + c.c + c.cs], ks.br, ks.bsr, bcolor(ks, ks.bcr), 0, 0);
		}
		for(cc := c.c; cc < c.c + c.cs && cc < n; cc++) {
			fight(tb.h[c.r*n + cc], ks.bt, ks.bst, bcolor(ks, ks.bct), 0, 1);
			fight(tb.h[(c.r + c.rs)*n + cc], ks.bb, ks.bsb, bcolor(ks, ks.bcb), 0, 0);
		}
	}
	for(r := 0; r < nr; r++) {
		rs := t.rows[r].st;
		for(c := 0; c < n; c++) {
			fight(tb.h[r*n + c], rs.bt, rs.bst, bcolor(rs, rs.bct), 1, 1);
			fight(tb.h[(r+1)*n + c], rs.bb, rs.bsb, bcolor(rs, rs.bcb), 1, 0);
		}
		fight(tb.v[r*(n+1)], rs.bl, rs.bsl, bcolor(rs, rs.bcl), 1, 1);
		fight(tb.v[r*(n+1) + n], rs.br, rs.bsr, bcolor(rs, rs.bcr), 1, 0);
		g := t.groups[r];
		if(g == nil)
			continue;
		gs := g.st;
		if(r == 0 || t.groups[r-1] != g)
			for(c = 0; c < n; c++)
				fight(tb.h[r*n + c], gs.bt, gs.bst, bcolor(gs, gs.bct), 2, 1);
		if(r == nr - 1 || t.groups[r+1] != g)
			for(c = 0; c < n; c++)
				fight(tb.h[(r+1)*n + c], gs.bb, gs.bsb, bcolor(gs, gs.bcb), 2, 0);
		fight(tb.v[r*(n+1)], gs.bl, gs.bsl, bcolor(gs, gs.bcl), 2, 1);
		fight(tb.v[r*(n+1) + n], gs.br, gs.bsr, bcolor(gs, gs.bcr), 2, 0);
	}
	# columns and column groups: left and right on their lines, top
	# and bottom on the outer ones; a group's columns within it
	c := 0;
	for(; cols != nil && c < n; cols = tl cols) {
		k := hd cols;
		span := colspan(k);
		if(c + span > n)
			span = n - c;
		if(k.st.display == Style->Dtablecolumngroup) {
			colfight(tb, k, c, span, 4);
			cc := c;
			for(j := 0; j < len k.kids && cc < c + span; j++) {
				col := k.kids[j];
				if(!iscolumn(col))
					continue;
				sp := colspan(col);
				if(cc + sp > c + span)
					sp = c + span - cc;
				colfight(tb, col, cc, sp, 3);
				cc += sp;
			}
		} else
			colfight(tb, k, c, span, 3);
		c += span;
	}
	st := b.st;
	for(r = 0; r < nr; r++) {
		fight(tb.v[r*(n+1)], st.bl, st.bsl, bcolor(st, st.bcl), 5, 0);
		fight(tb.v[r*(n+1) + n], st.br, st.bsr, bcolor(st, st.bcr), 5, 1);
	}
	for(c = 0; c < n; c++) {
		fight(tb.h[c], st.bt, st.bst, bcolor(st, st.bct), 5, 0);
		fight(tb.h[nr*n + c], st.bb, st.bsb, bcolor(st, st.bcb), 5, 1);
	}
	# a cell spanning columns or rows has no grid lines inside it: the
	# borders of the columns and rows it crosses stop at it
	# (border-collapse-spanning-cells-001)
	for(sl := t.cells; sl != nil; sl = tl sl) {
		sc := hd sl;
		for(sr := sc.r; sr < sc.r + sc.rs && sr < nr; sr++)
			for(scc := sc.c + 1; scc < sc.c + sc.cs && scc < n; scc++)
				tb.v[sr*(n+1) + scc] = ref Bd(0, Style->Bnone, 0, 9);
		for(sr = sc.r + 1; sr < sc.r + sc.rs && sr < nr; sr++)
			for(scc = sc.c; scc < sc.c + sc.cs && scc < n; scc++)
				tb.h[sr*n + scc] = ref Bd(0, Style->Bnone, 0, 9);
	}
	return tb;
}

# side: 0 for a candidate on the left of or above the line (it wins a
# full tie, CSS 2.2 §17.6.2.1), 1 for one on the right or below
# a border colour as painted: currentcolor is the owner's text colour
bcolor(st: ref St, c: int): int
{
	if(c == Style->Ccurrent)
		return st.color;
	return c;	# transparent (0) stays so
}

colfight(tb: ref Tb, k: ref Box, c, span, origin: int)
{
	n := tb.ncols;
	nr := tb.nrows;
	cs := k.st;
	for(r := 0; r < nr; r++) {
		fight(tb.v[r*(n+1) + c], cs.bl, cs.bsl, bcolor(cs, cs.bcl), origin, 1);
		fight(tb.v[r*(n+1) + c + span], cs.br, cs.bsr, bcolor(cs, cs.bcr), origin, 0);
	}
	for(cc := c; cc < c + span; cc++) {
		fight(tb.h[cc], cs.bt, cs.bst, bcolor(cs, cs.bct), origin, 1);
		fight(tb.h[nr*n + cc], cs.bb, cs.bsb, bcolor(cs, cs.bcb), origin, 0);
	}
}

fight(e: ref Bd, w, sty, col, origin, side: int)
{
	origin = origin*2 + side;
	if(e.style == Style->Bhidden)
		return;
	if(sty == Style->Bhidden) {
		e.w = 0;
		e.style = sty;
		e.origin = origin;
		return;
	}
	if(sty == Style->Bnone || w <= 0)
		return;
	take := e.style == Style->Bnone || w > e.w;
	if(!take && w == e.w) {
		take = stylerank(sty) > stylerank(e.style) ||
			stylerank(sty) == stylerank(e.style) && origin < e.origin;
	}
	if(take) {
		e.w = w;
		e.style = sty;
		e.color = col;
		e.origin = origin;
	}
}

stylerank(sty: int): int
{
	case sty {
	Style->Bdouble =>	return 8;
	Style->Bsolid =>	return 7;
	Style->Bdashed =>	return 6;
	Style->Bdotted =>	return 5;
	Style->Bridge =>	return 4;
	Style->Boutset =>	return 3;
	Style->Bgroove =>	return 2;
	Style->Binset =>	return 1;
	}
	return 0;
}

# a collapsed border straddles its grid line: this much lies before
# it (left or above) and the rest after
bhalf(w: int): int
{
	return w / 2;
}

# the widest border along a run of segments
widest(a: array of ref Bd, from, step, count: int): int
{
	w := 0;
	for(i := 0; i < count; i++)
		if(a[from + i*step].w > w)
			w = a[from + i*step].w;
	return w;
}

# a cell's borders in the collapsing model: its share of the borders
# on its four edges, the widest along each
cellhalves(t: ref Tgrid, c: ref Tcell)
{
	tb := t.tb;
	n := tb.ncols;
	nr := tb.nrows;
	k := c.box;
	rs := c.rs;
	if(c.r + rs > nr)
		rs = nr - c.r;
	cs := c.cs;
	if(c.c + cs > n)
		cs = n - c.c;
	wl := widest(tb.v, c.r*(n+1) + c.c, n+1, rs);
	wr := widest(tb.v, c.r*(n+1) + c.c + cs, n+1, rs);
	wt := widest(tb.h, c.r*n + c.c, 1, cs);
	wb := widest(tb.h, (c.r + rs)*n + c.c, 1, cs);
	k.bl = wl - bhalf(wl);
	k.br = bhalf(wr);
	k.bt = wt - bhalf(wt);
	k.bb = bhalf(wb);
}

# and the table's: the outer halves of the outer lines, no padding
tablehalves(t: ref Tgrid, b: ref Box)
{
	tb := t.tb;
	n := tb.ncols;
	nr := tb.nrows;
	b.bl = bhalf(widest(tb.v, 0, n+1, nr));
	w := widest(tb.v, n, n+1, nr);
	b.br = w - bhalf(w);
	b.bt = bhalf(widest(tb.h, 0, 1, n));
	w = widest(tb.h, nr*n, 1, n);
	b.bb = w - bhalf(w);
	b.pl = b.pr = b.pt = b.pb = 0;
}

# The column and column group boxes get the grid's extent of their
# spans, cell edge to cell edge, for their backgrounds (§17.5.1).
placecolumns(b: ref Box, cx, colw, rowy: array of int, sx, sy, rtl: int)
{
	n := len colw;
	nr := len rowy - 1;
	c := 0;
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(!iscolumn(k))
			continue;
		span := colspan(k);
		if(c + span > n)
			span = n - c;
		colbox(k, cx, colw, rowy, sx, sy, c, span, rtl);
		if(k.st.display == Style->Dtablecolumngroup) {
			cc := c;
			for(j := 0; j < len k.kids && cc < c + span; j++) {
				col := k.kids[j];
				if(!iscolumn(col))
					continue;
				sp := colspan(col);
				if(cc + sp > c + span)
					sp = c + span - cc;
				colbox(col, cx, colw, rowy, sx, sy, cc, sp, rtl);
				col.x -= k.x;	# in its group
				col.y -= k.y;
				cc += sp;
			}
		}
		c += span;
	}
}

# a column's span attribute; a group with columns in it spans theirs
colspan(k: ref Box): int
{
	if(k.st.display == Style->Dtablecolumngroup) {
		n := 0;
		for(j := 0; j < len k.kids; j++)
			if(iscolumn(k.kids[j]))
				n += colspan(k.kids[j]);
		if(n > 0)
			return n;
	}
	if(k.node != 0 && curdoc != nil)
		return spanattr(curdoc.attr(k.node, "span"), 1000);
	return 1;
}

colbox(k: ref Box, cx, colw, rowy: array of int, sx, sy, c, span, rtl: int)
{
	nr := len rowy - 1;
	k.w = k.h = 0;
	if(span <= 0 || nr <= 0)
		return;
	first := c;	# the leftmost of its columns
	if(rtl)
		first = c + span - 1;
	k.x = cx[first];
	k.y = rowy[0];
	k.w = sx * (span - 1);
	for(i := c; i < c + span; i++)
		k.w += colw[i];
	k.h = rowy[nr] - sy - k.y;
}

# the table box within a table's border box r: the captions above and
# below are outside it (CSS 2.2 §17.4)
tablerect(b: ref Box, r: Rect): Rect
{
	tb := b.tb;
	if(tb.nrows == 0 || tb.rows == nil || b.st.xposed && emptycaptions(b))
		return r;	# (no caption, laid out across: the table box is the wrapper's; a vertical-lr table's rows are mirrored from its edges, baseline-vertical)
	(nil, sy) := tspacing(b);
	top := tb.rows[0] - sy - b.bt - b.pt;
	bot := tb.rows[tb.nrows] + b.bb + b.pb;
	if(top <= 0 && bot >= b.h)
		return r;
	return Rect((r.min.x, r.min.y + top), (r.max.x, r.min.y + bot));
}

# the physical column (from the left) and grid line of logical ones
pcol(tb: ref Tb, c: int): int
{
	if(tb.rtl)
		return tb.ncols - 1 - c;
	return c;
}

pline(tb: ref Tb, c: int): int
{
	if(tb.rtl)
		return tb.ncols - c;
	return c;
}

# Paint a table's collapsed borders, each segment centred on its grid
# line; the horizontal ones reach out over the corners.
paintcollapsed(dst: ref Image, b: ref Box, r: Rect)
{
	tb := b.tb;
	n := tb.ncols;
	nr := tb.nrows;
	for(rr := 0; rr < nr; rr++)
		for(c := 0; c <= n; c++) {
			e := tb.v[rr*(n+1) + c];
			if(e.w <= 0)
				continue;
			x := r.min.x + tb.cols[pline(tb, c)];
			side(dst, Rect((x - bhalf(e.w), r.min.y + tb.rows[rr]), (x - bhalf(e.w) + e.w, r.min.y + tb.rows[rr+1])),
				e.w, e.color, e.style, 1, c < n);
		}
	for(rr = 0; rr <= nr; rr++)
		for(c = 0; c < n; c++) {
			e := tb.h[rr*n + c];
			if(e.w <= 0)
				continue;
			y := r.min.y + tb.rows[rr];
			# out to the far edges of the vertical borders at its ends
			lw := 0;
			rw := 0;
			if(rr < nr) {
				lw = tb.v[rr*(n+1) + c].w;
				rw = tb.v[rr*(n+1) + c + 1].w;
			}
			if(rr > 0) {
				if(tb.v[(rr-1)*(n+1) + c].w > lw)
					lw = tb.v[(rr-1)*(n+1) + c].w;
				if(tb.v[(rr-1)*(n+1) + c + 1].w > rw)
					rw = tb.v[(rr-1)*(n+1) + c + 1].w;
			}
			if(tb.rtl)
				(lw, rw) = (rw, lw);	# the line at its right end is logical c, physically on the left
			x0 := r.min.x + tb.cols[pcol(tb, c)] - bhalf(lw);
			x1 := r.min.x + tb.cols[pcol(tb, c) + 1] + rw - bhalf(rw);
			if(!tb.rtl && c > 0 && (p := tb.h[rr*n + c - 1]).w > 0 &&
			   (e.w < p.w || e.w == p.w && (stylerank(e.style) < stylerank(p.style) ||
			    stylerank(e.style) == stylerank(p.style) && e.origin/2 >= p.origin/2)))	# (a cell's beats a column group's: collapsed-border-large-cell)
				x0 += lw;	# the joint is the one before's, which wins it or came first (border-conflict-element-001d)
			else if(lw > e.w && rr > 0 && rr < nr)
				x0 += lw;	# a wider vertical border wins an inner joint (collapsed-border-large-cell; at the table's edge it reaches only the line's middle: blocks-025)
			if(rw > e.w && rr > 0 && rr < nr)
				x1 -= rw;
			side(dst, Rect((x0, y - bhalf(e.w)), (x1, y - bhalf(e.w) + e.w)), e.w, e.color, e.style, 0, rr < nr);
		}
}

rev2(l: list of (ref Box, ref Box)): list of (ref Box, ref Box)
{
	r: list of (ref Box, ref Box);
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

intlist(l: list of int, v: int): int
{
	for(; l != nil; l = tl l)
		if(hd l == v)
			return 1;
	return 0;
}

spanattr(s: string, max: int): int
{
	v := 0;
	for(i := 0; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
		v = v*10 + s[i] - '0';
	if(v < 1)
		return 1;
	if(v > max)
		return max;
	return v;
}

# column (min, max) widths, and percentages (-1 if none)
# The columns' minimum and maximum widths, percentages (-1 for none)
# with the padding and borders of the cell that gave one (a cell's
# percentage is of its content box; a column's is of the column), and
# which have a specified width.
tcfixed := 0;	# the table's layout is fixed: its cells' contents do not size its columns

tminwidth := 1;
tcolumns(t: ref Tgrid, tw: int): (array of int, array of int, array of real, array of int, array of int)
{
	n := t.ncols;
	mn := array[n] of {* => 0};
	mx := array[n] of {* => 0};
	pct := array[n] of {* => -1.0};
	pex := array[n] of {* => 0};
	fixw := array[n] of {* => 0};	# has a specified width
	fixv := array[n] of {* => 0};	# the widest specified
	hascell := array[n] of {* => 0};
	for(hl := t.cells; hl != nil; hl = tl hl)
		for(hi := (hd hl).c; hi < (hd hl).c + (hd hl).cs && hi < n; hi++)
			hascell[hi] = 1;
	for(i := 0; i < n; i++) {
		if(t.colw[i] > 0) {
			mn[i] = mx[i] = t.colw[i];
			fixw[i] = 1;
			fixv[i] = t.colw[i];
		}
		if(t.colpct[i] >= 0.0 && hascell[i])
			pct[i] = t.colpct[i];	# a percentage column with no cells takes nothing
	}
	# single-column cells first, then spanning ones spread their excess
	for(pass := 1; pass <= 2; pass++)
		for(cl := t.cells; cl != nil; cl = tl cl) {
			c := hd cl;
			if((pass == 1) != (c.cs == 1))
				continue;
			k := c.box;
			edges(k, 0);	# a percentage padding is of nothing while the columns are sized (tables/tentative/padding-percentage)
			if(t.tb != nil)
				cellhalves(t, c);
			(cmn, cmx) := contribution(k);
			ks := k.st;
			if(ks.width.kind == Style->Lpx && ks.width.pct != 0.0 && ks.width.px == 0.0) {
				if(c.cs == 1 && ks.width.pct > pct[c.c]) {
					pct[c.c] = ks.width.pct;
					pex[c.c] = 0;
					if(!ks.borderbox)
						pex[c.c] = hextra(k);
				}
			} else if(ks.width.kind == Style->Lpx && ks.width.pct == 0.0) {
				w := ir(ks.width.px);
				if(ks.maxwidth.kind == Style->Lpx && ks.maxwidth.pct == 0.0 && ks.maxwidth.px < ks.width.px)
					w = ir(ks.maxwidth.px);	# a max-width under it limits it, as browsers have a cell's (max-width-applies-to-007)
				if(!ks.borderbox)
					w += hextra(k);
				# its content's min-content width, its width aside: a
				# cell is never narrower (CSS Tables 3 §3.9.2,
				# table-cell-width-0), but in fixed layout (fixed-table-1)
				if(!tcfixed) {
					onw := nowidth;
					nowidth = k;
					(cn, nil) := intrinsic1(k);
					nowidth = onw;
					if(cn > cmn || tminwidth)
						cmn = cn;
				}
				if(w > cmn) {
					cmx = w;
					if(tcfixed || !tminwidth)
						cmn = w;
				} else
					cmx = cmn;
				if(c.cs == 1) {
					fixw[c.c] = 1;
					if(w > fixv[c.c])
						fixv[c.c] = w;
				}
			}
			if(c.cs == 1) {
				if(cmn > mn[c.c])
					mn[c.c] = cmn;
				if(cmx > mx[c.c])
					mx[c.c] = cmx;
				continue;
			}
			# spanning: grow the spanned columns in proportion to their
			# max; the spacing between them is the cell's too
			# (border-spacing-095)
			smn := t.sx * (c.cs - 1);
			smx := smn;
			for(j := c.c; j < c.c + c.cs; j++) {
				smn += mn[j];
				smx += mx[j];
			}
			# to the columns of no width of their own first, by their
			# max, equally when they have none (colspan-004)
			wt := mx;
			nauto := 0;
			for(j = c.c; j < c.c + c.cs; j++)
				if(!fixw[j] && pct[j] < 0.0)
					nauto++;
			if(nauto > 0 && nauto < c.cs) {
				wt = array[n] of {* => 0};
				amx := 0;
				for(j = c.c; j < c.c + c.cs; j++)
					if(!fixw[j] && pct[j] < 0.0)
						amx += mx[j];
				for(j = c.c; j < c.c + c.cs; j++)
					if(!fixw[j] && pct[j] < 0.0) {
						wt[j] = mx[j];
						if(amx == 0)
							wt[j] = 1;
					}
			}
			# a minimum goes to percentage columns too, though
			# not to those of a fixed width (table-colspan-percent-auto)
			wtn := wt;
			nfree := 0;
			for(j = c.c; j < c.c + c.cs; j++)
				if(!fixw[j])
					nfree++;
			if(nauto < nfree && nfree < c.cs) {
				wtn = array[n] of {* => 0};
				fmx := 0;
				for(j = c.c; j < c.c + c.cs; j++)
					if(!fixw[j])
						fmx += mx[j];
				for(j = c.c; j < c.c + c.cs; j++)
					if(!fixw[j]) {
						wtn[j] = mx[j];
						if(fmx == 0)
							wtn[j] = 1;
					}
			} else if(nauto < nfree)
				wtn = mx;
			if(cmn > smn && tminwidth) {
				# first to columns short of their maximum, up to it,
				# by how far short (CSS Tables 3 §3.10.1; column-visibility-004)
				room := array[n] of {* => 0};
				troom := 0;
				for(j = c.c; j < c.c + c.cs; j++)
					if(mx[j] > mn[j]) {
						room[j] = mx[j] - mn[j];
						troom += room[j];
					}
				if(troom > 0) {
					d := min(cmn - smn, troom);
					if(d == troom) {
						for(j = c.c; j < c.c + c.cs; j++)
							mn[j] += room[j];
					} else
						spread(mn, c.c, c.cs, d, room);
					smn += d;
				}
			}
			if(cmn > smn)
				spread(mn, c.c, c.cs, cmn - smn, wtn);
			if(cmx > smx)
				spread(mx, c.c, c.cs, cmx - smx, wt);
		}
	# a column of a specified width is that wide, or its minimum: a
	# cell of no width in it does not widen it to its content
	# (vertical-align-baseline-003's reference, a <col> of 80px)
	for(i = 0; i < n; i++) {
		if(fixw[i] && fixv[i] > 0)
			mx[i] = fixv[i];
		if(mx[i] < mn[i])
			mx[i] = mn[i];
	}
	return (mn, mx, pct, pex, fixw);
}

spread(a: array of int, c0, n, extra: int, weights: array of int)
{
	tot := 0;
	for(j := c0; j < c0 + n; j++)
		tot += weights[j];
	given := 0;
	for(j = c0; j < c0 + n; j++) {
		d := extra / n;
		if(tot > 0)
			d = extra * weights[j] / tot;
		if(j == c0 + n - 1)
			d = extra - given;
		a[j] += d;
		given += d;
	}
}

tspacing(b: ref Box): (int, int)
{
	if(b.st.collapse)
		return (0, 0);
	return (ir(b.st.spacingx), ir(b.st.spacingy));
}

# the table's intrinsic (min, max) border-box widths
# Columns a cell's width in pixels sizes, with a fraction: their sum
# is rounded once, not each rounded and summed (3.6px and 3.6px are
# 7, 4 and 3; 3.3px and 3.3px 3 and 4: subpixel-table-cell-width-001),
# the last such column taking the difference, as Chromium snaps them.
tpxfrac(t: ref Tgrid, mn, mx: array of int)
{
	n := len mn;
	fu := array[n] of {* => 0.0};
	for(sl := t.cells; sl != nil; sl = tl sl) {
		c := hd sl;
		wv := c.box.st.width;
		if(c.cs != 1 || wv.kind != Style->Lpx || wv.pct != 0.0 || mn[c.c] > mx[c.c])
			continue;
		u := wv.px;
		if(!c.box.st.borderbox)
			u += real hextra(c.box);
		if(ir(u) == mx[c.c] && u != real ir(u) && fu[c.c] == 0.0)
			fu[c.c] = u - real ir(u);
	}
	sum := 0.0;
	last := -1;
	tot := 0;
	for(i := 0; i < n; i++)
		if(fu[i] != 0.0) {
			sum += real mx[i] + fu[i];
			tot += mx[i];
			last = i;
		}
	if(last < 0)
		return;
	if((d := ir(sum) - tot) != 0 && mx[last] + d >= 0) {
		if(mn[last] == mx[last] || mn[last] > mx[last] + d)
			mn[last] += d;
		mx[last] += d;
	}
}

# A table's maximum width, sum (its columns' and spacing's), widened
# for its percentage columns: each to its maximum over its share, the
# rest to theirs over what the percentages leave, and as wide as can
# be when they take it all and something else wants room
# (percent-width-cell-dynamic)
Tablemax: con 1000000;
pctwiden(mx: array of int, pct: array of real, nil: array of int, sum: int): int
{
	sp := sum;	# the spacing: what the sum has besides the columns
	for(i := 0; i < len mx; i++)
		sp -= mx[i];
	w := sum;
	(psum, rest) := (0.0, 0);
	for(i = 0; i < len mx; i++)
		if(pct[i] > 0.0) {
			psum += pct[i];
			if((pw := ir(real mx[i] * 100.0 / pct[i]) + sp) > w)
				w = pw;
		} else if(pct[i] < 0.0)
			rest += mx[i];
	if(psum > 0.0 && rest > 0) {
		if(psum >= 100.0)
			w = Tablemax;
		else if((pw := ir(real rest * 100.0 / (100.0 - psum)) + sp) > w)
			w = pw;
	}
	if(w > Tablemax)
		w = Tablemax;
	return w;
}

tableintrinsic(b: ref Box): (int, int)
{
	return tableintrinsic1(b, 0);
}

# a table's maximum width as its own auto width is fitted to the room:
# widened for its percentage columns (pctwiden), which its contribution
# to its container is not (table-with-infinite-max-intrinsic-width)
tablepctmax(b: ref Box): int
{
	(nil, mx) := tableintrinsic1(b, 1);
	return mx;
}

tableintrinsic1(b: ref Box, widen: int): (int, int)
{
	t := tgrid(curdoc, b);
	if(t.tb != nil)
		tablehalves(t, b);
	tcfixed = b.st.tablefixed;
	(mn, mx, pct, pex, nil) := tcolumns(t, 0);
	tcfixed = 0;
	tpxfrac(t, mn, mx);
	(sx, nil) := tspacing(b);
	if(t.ncols == 0)
		sx = 0;
	smn := sx * (t.ncols + 1);
	smx := smn;
	for(i := 0; i < t.ncols; i++) {
		smn += mn[i];
		smx += mx[i];
	}
	for(cl := t.captions; cl != nil; cl = tl cl) {
		edges(hd cl, 0);	# (its borders and padding, set before it is laid out)
		(cmn, nil) := contribution(hd cl);
		if(cmn > smn)
			smn = cmn;
	}
	if(widen) {
		if(!b.st.tablefixed && (w := pctwiden(mx, pct, pex, smx)) > smx)
			smx = w;
		return (smn + hextra(b), max(smx, smn) + hextra(b));
	}
	if(smx < smn)
		smx = smn;	# (margin-right-applies-to-015)
	# its max-content unrounded: each column's cell's text unrounded
	# (laytable1's cfrac), so that what holds it measures it as laid out
	cf := array[t.ncols] of {* => 0.0};
	for(tl2 := t.cells; tl2 != nil; tl2 = tl tl2) {
		c := hd tl2;
		if(c.cs == 1 && cf[c.c] == 0.0)
			cf[c.c] = kidfrac(c.box, mx[c.c]);
	}
	sumf := 0.0;
	for(i = 0; i < t.ncols; i++)
		sumf += cf[i];
	if(sumf != 0.0 && ir(real smx + sumf) == smx) {
		b.fmx = real smx + sumf;
		b.fgen = laygen;
	}
	if(b.st.tablefixed && b.st.width.kind == Style->Lpx && b.st.width.pct > 0.0)
		return (smn + hextra(b), Tablemax);	# a fixed table of a percentage width: as wide as can be, as Blink has it (fixed-table-layout-with-percentage-width-in-flex-item)
	return (smn + hextra(b), smx + hextra(b));
}

# Absolutely positioned boxes among a table's parts (a positioned
# row group is a block, CSS 2.2 §9.7) await their containing block,
# with the table's content box start as their static position.
tableabs(l: ref L, t, b: ref Box)
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k))
			pend(l, ref Abs(k, cbof(l, k), t, t.bl + t.pl, t.bt + t.pt, nil, t.st.dirrtl, nil, icbof(k), 0, 0, nil));
		else if(isrowgroup(k) || k.kind == Krow)
			tableabs(l, t, k);
	}
}

laytable(l: ref L, b: ref Box, cbw, cbh: int)
{
	# its cells' baselines are read from their insides (measuring)
	outerm := measuring;
	measuring = 0;
	{
		laytable1(l, b, cbw, cbh);
	} exception e {
	"*" =>
		measuring = outerm;
		raise e;
	}
	measuring = outerm;
}

laytable1(l: ref L, b: ref Box, cbw, cbh: int)
{
	st := b.st;
	tableabs(l, b, b);
	t := tgrid(curdoc, b);
	if(t.tb != nil)
		tablehalves(t, b);
	n := t.ncols;
	(sx, sy) := tspacing(b);
	# no rows or no columns: no spacing round them either
	# (caption-relative-positioning: an empty table is no height)
	if(len t.rows == 0)
		sy = 0;
	if(n == 0)
		sx = 0;
	cw := b.w - hextra(b);	# the width the table's grid gets
	tcfixed = st.tablefixed;
	(mn, mx, pct, pex, fixw) := tcolumns(t, cw);
	tcfixed = 0;
	tpxfrac(t, mn, mx);
	summn := sx * (n + 1);
	summx := summn;
	for(i := 0; i < n; i++) {
		summn += mn[i];
		summx += mx[i];
	}
	# never narrower than a caption's minimum (§17.4; padding-right-applies-to-015)
	# (one given a width of its own overflows the table instead,
	# as Chromium has it: floats-wrap-bfc-006)
	for(cpl := t.captions; cpl != nil; cpl = tl cpl) {
		if((hd cpl).st.width.kind != Style->Lauto && summx > sx * (n + 1))
			continue;	# (an empty grid takes even a sized caption's: anonymous-table-box-width-001)
		edges(hd cpl, 0);
		(cmn, nil) := contribution(hd cpl);
		if(cmn > summn)
			summn = cmn;
		if(summx < summn)
			summx = summn;
	}
	autow := st.width.kind == Style->Lauto;
	if(autow && b.parent != nil && (b.parent.kind == Kflex || b.parent.kind == Kgrid && !islanes(b.parent))) {
		# a flex item: the width flexing gave it, but never narrower
		# than its columns (table-as-item-narrow-content); a grid
		# item the width its alignment gave it, stretched by default
		# (explicitly-sized-grid-item-as-table)
		if(cw < summn)
			cw = summn;
	} else if(autow) {
		# shrink to fit, between min and the available width;
		# percentage columns widen it: each to its maximum over its
		# share, the rest to theirs over what the percentages leave,
		# any width at all when they take it all (percent-width-cell-dynamic)
		w := pctwiden(mx, pct, pex, summx);
		if(w > cw)
			w = cw;
		w = clampw(b, w + hextra(b), cbw) - hextra(b);	# within its min-width and max-width (min-width-applies-to-013)
		if(w < summn)
			w = summn;
		cw = w;
	} else if(!st.tablefixed) {
		if(cw < summn)
			cw = summn;
	} else {
		# fixed layout: not the cells' contents, but the columns'
		# given widths plus the spacing, if that is more (§17.5.2.1)
		summf := sx * (n + 1);
		for(i = 0; i < n; i++)
			if(t.colw[i] > 0)
				summf += t.colw[i];
			else if(fixw[i])
				summf += mn[i];
		if(cw < summf)
			cw = summf;
	}
	b.w = cw + hextra(b);
	# column widths
	colw := array[n] of int;
	avail := cw - sx * (n + 1);
	if(st.tablefixed && !autow) {
		# fixw layout: specified widths, the rest shared equally
		fixedw := 0;
		nfree := 0;
		for(i = 0; i < n; i++) {
			if(t.colw[i] > 0)
				colw[i] = t.colw[i];
			else if(fixw[i])
				colw[i] = mn[i];	# a cell's width in the first row (§17.5.2.1)
			else if(pct[i] >= 0.0)
				colw[i] = ir(pct[i] * real avail / 100.0) + pex[i];
			else
				colw[i] = -1;
			if(colw[i] >= 0)
				fixedw += colw[i];
			else
				nfree++;
		}
		for(i = 0; i < n; i++)
			if(colw[i] < 0)
				colw[i] = nz(avail - fixedw) / nz1(nfree);
	} else {
		# percentages first, then between min and max; of a width
		# given with a fraction, their edges snapped, not each
		# width rounded (subpixel-table-cell-width-002)
		availf := real avail;
		if(st.width.kind == Style->Lpx && st.width.pct == 0.0 && !st.borderbox && ir(st.width.px) == cw)
			availf = st.width.px - real (sx * (n + 1));
		ppos := 0.0;
		omn := array[n] of int;
		omn[0:] = mn;
		for(i = 0; i < n; i++)
			if(pct[i] >= 0.0) {
				pw := pct[i] * availf / 100.0;
				w := ir(ppos + pw) - ir(ppos) + pex[i];
				ppos += pw;
				if(w > mn[i])
					mn[i] = mx[i] = w;
			}
		# the percentages take no more than the other columns' minimums
		# leave, the last given up first (percent-width-cell-dynamic)
		over := -avail;
		for(i = 0; i < n; i++)
			over += mn[i];
		for(i = n - 1; i >= 0 && over > 0; i--)
			if(pct[i] >= 0.0 && mn[i] > omn[i]) {
				d := min(over, mn[i] - omn[i]);
				mn[i] -= d;
				mx[i] = mn[i];
				over -= d;
			}
		tmn := 0;
		tmx := 0;
		for(i = 0; i < n; i++) {
			tmn += mn[i];
			tmx += mx[i];
		}
		if(avail <= tmn) {
			for(i = 0; i < n; i++)
				colw[i] = mn[i];
		} else if(avail <= tmx && tmx > tmn) {
			# the columns of a specified width grow to it first, then
			# the others to their maximum (CSS Tables 3 §3.9.3, the
			# min-content-specified guess; inline-formatting-context-015)
			tsp := 0;
			for(i = 0; i < n; i++)
				if(fixw[i] && pct[i] < 0.0)
					tsp += mx[i];
				else
					tsp += mn[i];
			if(avail <= tsp && tsp > tmn) {
				f := real (avail - tmn) / real (tsp - tmn);
				for(i = 0; i < n; i++) {
					colw[i] = mn[i];
					if(fixw[i] && pct[i] < 0.0)
						colw[i] += ir(f * real (mx[i] - mn[i]));
				}
			} else if(tmx > tsp) {
				f := real (avail - tsp) / real (tmx - tsp);
				for(i = 0; i < n; i++) {
					if(fixw[i] && pct[i] < 0.0)
						colw[i] = mx[i];
					else
						colw[i] = mn[i] + ir(f * real (mx[i] - mn[i]));
				}
			} else {
				f := real (avail - tmn) / real (tmx - tmn);
				for(i = 0; i < n; i++)
					colw[i] = mn[i] + ir(f * real (mx[i] - mn[i]));
			}
		} else {
			# wider than the content wants: the rest goes to the auto
			# columns by their max width, and to the others only if there
			# are none (CSS Tables 3 §3.9.3, simplified)
			for(i = 0; i < n; i++)
				colw[i] = mx[i];
			wt := array[n] of {* => 0};
			nauto := 0;
			for(i = 0; i < n; i++)
				if(!fixw[i] && pct[i] < 0.0) {
					wt[i] = mx[i];
					nauto++;
				}
			if(nauto == 0)
				wt = mx;
			tw := 0;
			for(i = 0; i < n; i++)
				tw += wt[i];
			if(tw == 0) {
				# no widths to go by: equally, among the auto ones if any
				for(i = 0; i < n; i++)
					if(nauto == 0 || !fixw[i] && pct[i] < 0.0)
						wt[i] = 1;
			}
			if(n > 0)
				spread(colw, 0, n, avail - tmx, wt);
		}
	}
	# fix rounding so the columns fill the table exactly
	tot := 0;
	for(i = 0; i < n; i++)
		tot += colw[i];
	if(n > 0 && tot != avail && avail > 0)
		colw[n-1] += avail - tot;
	# a collapsed column is removed, its width and spacing with it,
	# and the table shrinks by as much (§17.5.5)
	hidw := array[n] of {* => 0};
	for(i = 0; i < n; i++)
		if(t.colhid[i]) {
			cw -= colw[i] + sx;
			hidw[i] = colw[i];
			colw[i] = 0;
		}
	b.w = cw + hextra(b);
	colx := array[n + 1] of int;
	x := b.bl + b.pl + sx;
	for(i = 0; i < n; i++) {
		colx[i] = x;
		if(!t.colhid[i])
			x += colw[i] + sx;
	}
	colx[n] = x;
	# where each column is, right to left in a right-to-left table
	cx := colx;
	if(st.dirrtl) {
		cx = array[n] of int;
		start := b.bl + b.pl;
		for(i = 0; i < n; i++)
			cx[i] = start + cw - (colx[i] - start) - colw[i];
	}

	# captions above (or below); the table box's borders and padding,
	# collapsed or not, are at the grid's edge, so the captions lie
	# outside them (CSS 2.2 §17.4; root-box-002)
	y := 0;
	capth := y;
	for(cl := t.captions; cl != nil; cl = tl cl) {
		k := hd cl;
		if(k.st.captionbottom)
			continue;
		y = laycaption(l, k, b, cw, y);
	}
	capth = y - capth;
	gridtop := y + b.bt + b.pt;
	nr := len t.rows;
	rowh := array[nr] of {* => 0};
	rowspec := array[nr] of {* => 0};	# the row's height was specified (by it or a cell)
	for(r := 0; r < nr; r++) {
		row := t.rows[r];
		edges(row, cw);
		if((sh := spech(row, row.st.height, -1)) > 0) {
			rowh[r] = sh;
			rowspec[r] = 1;
		}
	}
	# lay each cell out at its width; single-row cells set row heights
	for(cl2 := t.cells; cl2 != nil; cl2 = tl cl2) {
		c := hd cl2;
		k := c.box;
		w := colx[c.c + c.cs] - sx - colx[c.c];
		# a cell in a collapsed column is gone; one crossing it is
		# clipped to what is left of it (§17.5.5)
		nhid := 0;
		for(i = c.c; i < c.c + c.cs; i++)
			nhid += t.colhid[i];
		edges(k, cw - 2*sx);	# then of the table's width less the spacing at its ends (Blink, Gecko)
		if(nhid > 0)
			k.clip = 1;
		fw := w;	# the width the content is laid out at: with the collapsed columns
		lead := 0;	# of which before the first column still showing
		if(nhid == c.cs) {
			w = fw = 0;
			k.bl = k.br = k.bt = k.bb = 0;
			k.pl = k.pr = k.pt = k.pb = 0;
		} else if(nhid > 0) {
			nlead := 0;
			for(i = c.c; i < c.c + c.cs; i++)
				if(t.colhid[i]) {
					fw += hidw[i] + sx;
					if(i == c.c + nlead) {
						nlead++;
						lead += hidw[i];	# the spacing goes from the table, not the content
					}
				}
		}
		if(t.tb != nil)
			cellhalves(t, c);
		k.w = fw;
		layblock(l, k, fw, -1, nil, 0, 0);
		if(fw != w) {
			# the content over the collapsed columns is cut away: what
			# is before the first visible column slides out to the left
			k.w = w;
			shiftx(k, -lead);
		}
		if(c.rs == 1 && k.h > rowh[c.r] && nhid < c.cs)
			rowh[c.r] = k.h;
		if(c.rs == 1 && k.st.height.kind == Style->Lpx && k.st.height.pct == 0.0)
			rowspec[c.r] = 1;
		if(c.rs == 1 && k.st.valign == Style->VAbaseline)
			c.base = cellbaseline(k);
	}
	# baseline-aligned cells of a row share a baseline, the lowest of
	# theirs; the others move down to it, and the row grows to hold
	# them (§17.5.3)
	rowbase := array[nr] of {* => -1};
	for(cl2 = t.cells; cl2 != nil; cl2 = tl cl2) {
		c := hd cl2;
		if(c.base >= 0 && c.base > rowbase[c.r])
			rowbase[c.r] = c.base;
	}
	for(cl2 = t.cells; cl2 != nil; cl2 = tl cl2) {
		c := hd cl2;
		if(c.base >= 0 && rowbase[c.r] - c.base + c.box.h > rowh[c.r])
			rowh[c.r] = rowbase[c.r] - c.base + c.box.h;
	}
	for(cl2 = t.cells; cl2 != nil; cl2 = tl cl2) {
		c := hd cl2;
		if(c.rs < 2)
			continue;
		have := sy * (c.rs - 1);
		for(r = c.r; r < c.r + c.rs; r++)
			have += rowh[r];
		if(c.box.h > have)
			rowh[c.r + c.rs - 1] += c.box.h - have;
	}
	# a specified table height, within its min and max, grows the rows
	sh := specheight(b, cbh);
	if(sh >= 0)
		sh = clamph(b, sh, cbh);
	else if((tmh := spech(b, b.st.minheight, cbh)) > 0 && b != imposed && b != asauto)
		sh = tmh;	# an auto height's min-height grows them too (min-height-applies-to-013)
	else if(b.st.height.kind == Style->Lauto && b != imposed && b != asauto && (rh := ratioh(b, b.w)) >= 0)
		sh = clamph(b, rh, cbh);	# its height from its width through its ratio, as a minimum for its rows (aspect-ratio/table-element-001)
	if(sh >= 0 && b == imposed) {
		# a flex container's size is the wrapper's, its captions
		# with it (table-as-item-stretch-cross-size)
		by := 0;
		for(cl = t.captions; cl != nil; cl = tl cl)
			if((hd cl).st.captionbottom)
				by = laycaption(l, hd cl, b, cw, by);
		sh -= capth + by;
	}
	if(sh >= 0) {
		gh := sy * (nr + 1);
		for(r = 0; r < nr; r++)
			gh += rowh[r];
		# the height is the table box's: captions are outside it (§17.4)
		extra := sh - vextra(b) - gh;
		if(extra > 0 && nr > 0) {
			# to the rows of unspecified height, equally; failing
			# any, to all in proportion (§17.5.3 leaves it open)
			wt := array[nr] of int;
			nauto := 0;
			for(r = 0; r < nr; r++) {
				wt[r] = !rowspec[r];
				nauto += wt[r];
			}
			if(nauto == 0)
				wt = rowh;
			spread(rowh, 0, nr, extra, wt);
		}
	}
	# a row as tall as a cell of a height given in fractions (37.4px)
	# is that tall, its edges snapped where they fall, as blocks of that
	# height are (subpixel-table-cell-height-001)
	rowf := array[nr] of {* => 0.0};
	if(sh < 0)
		for(cl2 = t.cells; cl2 != nil; cl2 = tl cl2) {
			c := hd cl2;
			if(c.rs == 1 && c.box.h == rowh[c.r] && !rowspec2(t.rows[c.r]) && (f := spechfrac(c.box, -1, c.box.h)) > rowf[c.r])
				rowf[c.r] = f;
		}
	rowy := array[nr + 1] of int;
	y = gridtop + sy;
	yr := real y;
	for(r = 0; r < nr; r++) {
		rowy[r] = y;
		if(rowf[r] != 0.0) {
			e := yr + real rowh[r] + rowf[r];
			rowh[r] = ir(e) - y;
			yr = e + real sy;
		} else
			yr += real (rowh[r] + sy);
		y = ir(yr);
	}
	rowy[nr] = y;
	b.tb = t.tb;
	if(b.tb == nil)
		b.tb = ref Tb(n, nr, nil, nil, nil, nil, 0);	# the grid lines
	b.tb.cols = colx;
	b.tb.rows = rowy;
	b.tb.rtl = st.dirrtl;
	placecolumns(b, cx, colw, rowy, sx, sy, st.dirrtl);
	# rows and groups as boxes, then cells within their rows
	for(r = 0; r < nr; r++) {
		row := t.rows[r];
		g := t.groups[r];
		ox := 0;
		oy := 0;
		if(g != nil) {
			ox = g.x;
			oy = g.y;
		}
		# rows and row groups span the columns, inside the spacing at
		# the table's edges (visibility-collapse-border-spacing-001)
		row.x = b.bl + b.pl + sx - ox;
		row.y = rowy[r] - oy;
		row.w = max(0, cw - 2*sx);
		row.h = rowh[r];
		if(g != nil && (r == 0 || t.groups[r-1] != g)) {
			# the group spans its rows
			last := r;
			while(last + 1 < nr && t.groups[last + 1] == g)
				last++;
			g.x = b.bl + b.pl + sx;
			g.y = rowy[r];
			g.w = max(0, cw - 2*sx);
			g.h = rowy[last] + rowh[last] - rowy[r];
			row.x = 0;
			row.y = 0;
		} else if(g != nil) {
			row.x = 0;
			row.y = rowy[r] - g.y;
		}
	}
	# a column as wide as its cell's text rounded is that much narrower
	# or wider in fact: the cells after it have their text where it
	# would then be, to the fraction (a cell's text going on from the
	# one before it as a line's would)
	cfrac := array[n] of {* => 0.0};
	for(cl2 = t.cells; cl2 != nil; cl2 = tl cl2) {
		c := hd cl2;
		if(c.cs == 1 && cfrac[c.c] == 0.0)
			cfrac[c.c] = boxfrac(c.box);
	}
	for(cl2 = t.cells; cl2 != nil; cl2 = tl cl2) {
		c := hd cl2;
		p := 0.0;
		if(!st.dirrtl)
			for(i = 0; i < c.c; i++)
				p += cfrac[i];
		c.box.pfx = p;
	}
	# and the table is as much wider unrounded: what follows it (a
	# cell after a table nested in one) too
	sumf := 0.0;
	for(i = 0; i < n; i++)
		sumf += cfrac[i];
	if(autow && sumf != 0.0 && ir(real cw + sumf) == cw) {
		b.fmx = real cw + sumf;
		b.fgen = laygen;
	}
	for(cl2 = t.cells; cl2 != nil; cl2 = tl cl2) {
		c := hd cl2;
		k := c.box;
		h := rowy[c.r + c.rs - 1] + rowh[c.r + c.rs - 1] - rowy[c.r];
		# the content's height: the cell's own when that came from its
		# content (child margins that collapsed through it included),
		# else measured, as a specified height may be less than the content
		contenth := k.h;
		if(k.st.height.kind != Style->Lauto)
			contenth = contentheight(k);
		# the row's height is definite for the cell's content when the
		# table's or the row's own height is (browsers resolve a
		# percentage inside an auto-height table's cell to auto)
		rowh := c.row.st.height;
		if(sh >= 0 || rowh.kind == Style->Lpx && rowh.pct == 0.0) {
			imposeh(l, k, h, k.w - hextra(k), h);
			if(heightmatters(k))
				contenth = h;	# laid out again to fill the cell
		} else
			k.h = h;
		# vertical-align within the cell
		va := k.st.valign;
		dy := 0;
		case va {
		Style->VAmiddle =>
			dy = (h - contenth)/2;
		Style->VAbottom =>
			dy = h - contenth;
		Style->VAbaseline =>
			if(c.base >= 0)
				dy = rowbase[c.r] - c.base;
		}
		if(dy > 0)
			shiftcontent(k, dy);
		# coordinates relative to the cell's row
		row := c.row;
		rx := row.x;
		ry := row.y;
		g := rowgroupof(t, row);
		if(g != nil) {
			rx += g.x;
			ry += g.y;
		}
		k.x = cx[c.c] - rx;
		if(st.dirrtl)
			k.x = cx[c.c + c.cs - 1] - rx;
		k.y = rowy[c.r] - ry;
		relative(k, cw, fixedh(row));
	}
	# relatively positioned rows and row groups move once their cells
	# are placed within them (position-relative-table-tr-top, -tbody-top);
	# a percentage inset is of the part holding it, as specified
	# (position-relative-011, -012, -013)
	for(r = 0; r < nr; r++) {
		g := t.groups[r];
		if(g != nil)
			relative(t.rows[r], cw, fixedh(g));
		else
			relative(t.rows[r], cw, fixedh(b));
		if(g != nil && (r == 0 || t.groups[r-1] != g))
			relative(g, cw, fixedh(b));
	}
	capsh := gridtop - b.bt - b.pt;	# the captions, above and below, outside the table box
	y += b.bb + b.pb;	# past the bottom border (half, collapsed)
	gridbot := y;
	for(cl = t.captions; cl != nil; cl = tl cl) {
		k := hd cl;
		if(k.st.captionbottom)
			y = laycaption(l, k, b, cw, y);
	}
	capsh += y - gridbot;
	h := y;
	if(sh + capsh > h)
		h = sh + capsh;
	b.h = h;
}

curdoc: ref Doc;

# a cell's baseline: its first in-flow line box's, from its top border
# edge (§17.5.3); -1 for a cell with none, which is not baseline-aligned
# but sits at the row's top, as browsers have it (baseline-empty-cell-001)
cellbaseline(k: ref Box): int
{
	(ok, by) := firstbaseline(k);
	if(ok)
		return by;
	return -1;
}

rowgroupof(t: ref Tgrid, row: ref Box): ref Box
{
	for(i := 0; i < len t.rows; i++)
		if(t.rows[i] == row)
			return t.groups[i];
	return nil;
}

laycaption(l: ref L, k, b: ref Box, cw, y: int): int
{
	x := b.bl + b.pl;
	if(b.st.collapse) {
		# outside the collapsed borders: the table's whole width
		cw += hextra(b);
		x = 0;
	}
	edges(k, cw);
	sizew(k, cw, -1);
	layblock(l, k, cw, -1, nil, 0, 0);
	k.x = x + k.ml;
	k.y = y + k.mt;
	end := k.y + k.h + k.mb;
	relative(k, cw, -1);	# (position-relative-table-caption)
	return end;
}

# move a box's content down (vertical-align in table cells)
shiftcontent(b: ref Box, dy: int)
{
	forget(b);
	for(i := 0; i < len b.lines; i++) {
		ln := b.lines[i];
		ln.y += dy;
		ln.base += dy;
		for(j := 0; j < len ln.frags; j++) {
			f := ln.frags[j];
			f.y += dy;
			f.base += dy;
			if(f.kind == Fatomic)
				f.box.y += dy;
		}
	}
	if(b.lines == nil)
		for(i = 0; i < len b.kids; i++)
			b.kids[i].y += dy;
}

# the content of b moved dx to the right
shiftx(b: ref Box, dx: int)
{
	forget(b);
	for(i := 0; i < len b.lines; i++) {
		ln := b.lines[i];
		for(j := 0; j < len ln.frags; j++)
			shiftfrag(ln.frags[j], dx, 0);
	}
	if(b.lines == nil)
		for(i = 0; i < len b.kids; i++)
			b.kids[i].x += dx;
}

# ---- positioning (CSS 2.2 §9.3, §10.3.7, §10.6.4) ----

ispositioned(b: ref Box): int
{
	return b.st.position != Style->Pstatic;
}

# the containing block of an absolutely positioned box: its nearest
# positioned ancestor, or nil for the initial containing block
cbof(l: ref L, k: ref Box): ref Box
{
	if(k.st.position == Style->Pfixed)
		return nil;
	# A positioned inline box's padding box would be the containing
	# block (CSS 2.2 §10.1); its block container stands in for it,
	# which places the box rather than never laying it out.
	for(p := k.parent; p != nil; p = p.parent)
		if(isabscb(p) && p.kind != Kinline)
			return p;
	return nil;
}

# the positioned inline box that is k's containing block, if the
# nearest positioned ancestor is one
icbof(k: ref Box): ref Box
{
	if(k.st.position == Style->Pfixed)
		return nil;
	for(p := k.parent; p != nil; p = p.parent) {
		if(isabscb(p)) {
			if(p.kind == Kinline)
				return p;
			return nil;
		}
		if(p.icbsplit != nil)
			return p.icbsplit;	# a block the positioned inline held
	}
	return nil;
}

# A positioned inline box's containing block: its padding box, from
# its first fragment's start to its last fragment's end (CSS 2.2
# §10.1), in the coordinates of the block container cb that holds
# the lines; nil when it has no fragment yet (position-absolute-in-
# inline-003)
inlinearea(cb, p: ref Box): ref Rect
{
	(ok, r) := spanextent(cb, p, 0, 0, 0, Rect((0, 0), (0, 0)));
	if(!ok)
		return nil;
	return ref r;
}

# A positioned inline box with no fragment (nothing in flow in it):
# an empty rectangle where it is, which is where the box would have
# been (nested-inline-abspos-child)
emptyicb(a: ref Abs, cb: ref Box): ref Rect
{
	sx := a.sx;
	sy := a.sy;
	if(a.frag != nil)
		sx = a.frag.x;
	for(p := a.sparent; p != nil && p != cb; p = p.parent) {
		sx += p.x;
		sy += p.y;
	}
	# moved by its own offset and its positioned inline ancestors', as
	# its fragments would have been (abspos-inline-008)
	for(p = a.icb; p != nil && p != cb && p.kind == Kinline; p = p.parent)
		if(p.st.position == Style->Prelative) {
			# (a percentage top against the height of the block holding
			# the line, where that is definite: position-relative-004)
			for(q := p.parent; q != nil && q.kind == Kinline; q = q.parent)
				;
			qh := -1;
			if(q != nil)
				qh = fixedh(q);
			(dx, dy) := reloffset(p, cb.w - hextra(cb), qh);
			sx += dx;
			sy += dy;
		}
	return ref Rect((sx, sy), (sx, sy));
}

# what relative() would move an inline box by
reloffset(k: ref Box, cbw, cbh: int): (int, int)
{
	(ox, oy) := (k.x, k.y);
	relative(k, cbw, cbh);
	(dx, dy) := (k.x - ox, k.y - oy);
	(k.x, k.y) = (ox, oy);
	return (dx, dy);
}

# nothing but the ends of inline boxes before frag j on ln (in its
# logical order)
linehead(ln: ref Line, j: int): int
{
	for(i := 0; i < j; i++)
		if(ln.frags[i].kind != Fspan && !(ln.frags[i].kind == Ftext && ln.frags[i].text == ""))
			return 0;
	return 1;
}

spanextent(b, p: ref Box, ox, oy, ok: int, r: Rect): (int, Rect)
{
	for(i := 0; i < len b.lines; i++) {
		ln := b.lines[i];
		for(j := 0; j < len ln.frags; j++) {
			f := ln.frags[j];
			if(f.kind == Fatomic) {
				(ok, r) = spanextent(f.box, p, ox + f.box.x, oy + f.box.y, ok, r);	# (an inline-block holding it: position-absolute-in-inline-005)
				continue;
			}
			# a block inside the inline splits it into pieces, each a
			# box of its own: the pieces are one inline here (position-absolute-in-inline-003)
			if(f.kind != Fspan || f.box != p && (p.node == 0 || f.box.node != p.node))
				continue;
			(se, ee, ew) := (leftedge(f), rightedge(f), p.mr + p.br + p.pr);
			if(p.st.dirrtl)
				(se, ee, ew) = (ee, se, p.ml + p.bl + p.pl);
			if(ok && ee && !se && f.w <= ew && linehead(ln, j))
				continue;	# its end alone, after a forced break: that ends it on the break's line (position-absolute-in-inline-009)
			x0 := ox + f.x;
			x1 := x0 + f.w;
			if(leftedge(f))
				x0 += p.ml + p.bl;
			if(rightedge(f))
				x1 -= p.mr + p.br;
			fr := Rect((x0, oy + f.y + p.bt), (x1, oy + f.y + f.h - p.bb));
			# the top and start edge of the first fragment, the bottom
			# and end edge of the last (CSS 2.1 §10.1, position-absolute-in-inline-005)
			if(!ok)
				r = fr;
			else {
				r.max.y = fr.max.y;
				if(p.st.dirrtl)
					r.min.x = fr.min.x;
				else
					r.max.x = fr.max.x;
			}
			ok = 1;
		}
	}
	if(b.lines == nil)
		for(i = 0; i < len b.kids; i++) {
			k := b.kids[i];
			if(k.kind == Kinline || k.kind == Ktext)
				continue;
			(ok, r) = spanextent(k, p, ox + k.x, oy + k.y, ok, r);
		}
	return (ok, r);
}

# a flex container's content box, in the coordinates of the
# containing block cb that holds it (or is it): the static position
# rectangle of its absolutely positioned children (Flexbox §4.1)
flexarea(cb, fcb: ref Box): ref Rect
{
	x := fcb.bl + fcb.pl;
	y := fcb.bt + fcb.pt;
	for(p := fcb; p != nil && p != cb; p = p.parent) {
		x += p.x;
		y += p.y;
	}
	return ref Rect((x, y), (x + fcb.w - hextra(fcb), y + fcb.h - vextra(fcb)));
}

# how a flex container's absolutely positioned child aligns in its
# static position rectangle along the x (horiz 1) or y axis: as the
# sole item, by the container's justify-content on the main axis and
# the item's align-self on the cross axis (position-absolute-center-001)
flexspalign(a: ref Abs, k: ref Box, horiz: int): int
{
	fcb := a.sparent;
	main := a.flexsp == 1 && horiz || a.flexsp == 2 && !horiz;
	if(main) {
		case fcb.st.justifycontent {
		Style->ALend or Style->ALright or Style->ALflowend =>
			return Style->ALend;
		Style->ALcenter or Style->ALaround or Style->ALevenly =>
			return Style->ALcenter;
		}
		return Style->ALstart;
	}
	al := k.st.alignself;
	if(al == Style->ALauto)
		al = fcb.st.alignitems;
	case al {
	Style->ALend or Style->ALflowend =>
		return Style->ALend;
	Style->ALcenter =>
		return Style->ALcenter;
	}
	return Style->ALstart;
}

# and whether that alignment is "safe", keeping a box that overflows
# the rectangle at its start (flex-abspos-staticpos-align-self-safe-001)
flexspsafe(a: ref Abs, k: ref Box, horiz: int): int
{
	fcb := a.sparent;
	main := a.flexsp == 1 && horiz || a.flexsp == 2 && !horiz;
	if(main)
		return fcb.st.safe & 2;
	if(k.st.alignself == Style->ALauto)
		return fcb.st.safe & 4;
	return k.st.safe & 4;
}

# an item's align-self (or its container's align-items) is safe
itemsafe(b, k: ref Box): int
{
	if(k.st.alignself == Style->ALauto)
		return b.st.safe & 4;
	return k.st.safe & 4;
}

# A grid's absolutely positioned child aligns in its static rectangle
# by its own justify-self or align-self, auto being the grid's
# justify-items or align-items (Grid 2 §9.2, Align 3 §6); in the
# inline axis start and end follow the grid's direction
# (grid-abspos-staticpos-align-self-001, -rtl-001, -align-items-center).
gridspalign(a: ref Abs, k: ref Box, horiz: int): int
{
	g := a.sparent;
	al := k.st.alignself;
	bit := 4;
	if(horiz) {
		al = k.st.justifyself;
		bit = 8;
	}
	from := k.st;
	if(al == Style->ALauto) {
		from = g.st;
		al = g.st.alignitems;
		if(horiz)
			al = g.st.justifyitems;
	}
	rtl := horiz && g.st.dirrtl;
	if(horiz && from.safe & (bit << 8) && k.st.dirrtl != g.st.dirrtl)
		rtl = !rtl;	# self-start and self-end: the item's direction (grid-abspos-staticpos-justify-self-rtl-002)
	ki := k;
	if(k.orth != nil)
		ki = k.orth;
	if(!horiz && g.st.xposed && from.safe & (bit << 8) && !vert(ki.st.wmode) &&
	   (g.st.wmode == Style->WMvrl || g.st.wmode == Style->WMsrl) != ki.st.dirrtl)
		rtl = !rtl;	# a horizontal item's own start across a vertical grid: its left, the block end of vertical-rl (grid-abspos-staticpos-align-self-vertWM-002)
	case al {
	Style->ALend or Style->ALflowend or Style->ALlastbaseline =>
		# (last baseline's fallback is safe end)
		if(rtl)
			return Style->ALstart;
		return Style->ALend;
	Style->ALcenter =>
		return Style->ALcenter;
	Style->ALright =>
		if(horiz)
			return Style->ALend;
	Style->ALleft =>
		if(horiz)
			return Style->ALstart;
	}
	# in grid lanes, a reversed axis starts at its end, where the
	# items pile from (row-grid-lanes-oof-fill-reverse-001)
	if(islanes(g)) {
		down := lanesdown(g);
		rev := g.st.lanesdir & 4;	# fill-reverse: the stacking axis
		if(horiz == down)
			rev = g.st.lanesdir & 8;	# track-reverse: the tracks' axis
		if(rev)
			rtl = !rtl;
	}
	if(rtl)
		return Style->ALend;
	return Style->ALstart;
}

# relative and sticky positioning: shift the box after it is placed
# a table part's height when it is a length, else -1
# b's content height where it is definite: a length, or a percentage
# of its parent's definite height; -1 otherwise
defch(b: ref Box): int
{
	h := b.st.height;
	if(h.kind != Style->Lpx || h.e != nil)
		return -1;
	v := ir(h.px);
	if(h.pct != 0.0) {
		if(h.px != 0.0 || b.parent == nil || (ph := defch(b.parent)) < 0)
			return -1;
		v = ir(h.pct * real ph / 100.0);
	}
	if(b.st.borderbox)
		v -= vextra(b);
	if(v < 0)
		v = 0;
	return v;
}

fixedh(b: ref Box): int
{
	h := b.st.height;
	if(h.kind != Style->Lpx || h.pct != 0.0 || h.e != nil)
		return -1;
	return ir(h.px);
}

relative(k: ref Box, cbw, cbh: int)
{
	st := k.st;
	if(st.position != Style->Prelative)
		return;	# (a sticky box moves only where scrolling would take it past its inset: stickies, after layout)
	# both left and right set: the one at the containing block's start wins (§9.4.3)
	rtl := st.dirrtl;
	if(k.parent != nil)
		rtl = k.parent.st.dirrtl;
	if(st.left.kind != Style->Lauto && (st.right.kind == Style->Lauto || !rtl))
		k.x += res(st.left, cbw);
	else if(st.right.kind != Style->Lauto)
		k.x -= res(st.right, cbw);
	if(k.parent != nil && quirkpass(k.parent))
		cbh = -1;	# the quirk's height is for sizing only (whatwg/quirks#94)
	if(st.top.kind != Style->Lauto && (cbh >= 0 || st.top.pct == 0.0 && st.top.kind != Style->Lcalc))
		k.y += res(st.top, cbh);
	else if(st.bottom.kind != Style->Lauto && (cbh >= 0 || st.bottom.pct == 0.0 && st.bottom.kind != Style->Lcalc))
		k.y -= res(st.bottom, cbh);
}

# b is laid out: lay out the absolutely positioned boxes it contains
positioned(l: ref L, b: ref Box)
{
	if(!isabscb(b) || l.pending == nil)
		return;
	# (most positioned boxes contain none of those pending: found with
	# no list made, as it is asked of every one, on every pass)
	for(q := l.pending; q != nil; q = tl q)
		if((hd q).cb == b)
			break;
	if(q == nil)
		return;
	mine, rest: list of ref Abs;
	for(p := l.pending; p != nil; p = tl p)
		if((hd p).cb == b)
			mine = hd p :: mine;
		else
			rest = hd p :: rest;
	if(mine == nil)
		return;
	l.pending = nil;
	for(; rest != nil; rest = tl rest)
		l.pending = hd rest :: l.pending;
	# the padding box, in b's border-box coordinates
	pr := Rect((b.bl, b.bt), (b.w - b.br, b.h - b.bb));
	for(; mine != nil; mine = tl mine) {
		a := hd mine;
		if(a.icb != nil && a.area == nil)
			a.area = inlinearea(b, a.icb);
		if(a.icb != nil && a.area == nil && !underclamp(a.icb))
			a.area = emptyicb(a, b);
		if(a.flexsp >= 1 && a.flexsp <= 3 && a.area == nil) {
			a.area = flexarea(b, a.sparent);
			if(a.flexsp == 3 && a.garea != nil)
				a.area = ref (*a.garea).addpt(a.area.min.sub((a.sparent.bl + a.sparent.pl, a.sparent.bt + a.sparent.pt)));
		}
		layabs(l, a, b, pr);
		if(a.icb != nil && a.area == nil && underclamp(a.icb))
			clamphide(a.box);	# its inline containing block is after line-clamp's last line (line-clamp-with-abspos-015, -017)
	}
}

# b is inside a line-clamp container
underclamp(b: ref Box): int
{
	for(p := b.parent; p != nil; p = p.parent)
		if(clampof(p) != 0)
			return 1;
	return 0;
}

# An open popover is in the top layer, and its static position is the
# initial containing block's start in its own writing mode and
# direction (Position 3 §4.1, top-layer-box-uses-icb-*): with no inset
# set, the two at that corner are 0
toplayer(k: ref Box)
{
	st := k.st;
	if(k.node <= 0 || curdoc == nil || !curdoc.hasattr(k.node, Dom->POPOPEN) || !curdoc.hasattr(k.node, "popover") ||
	   !st.left.isauto() || !st.right.isauto() || !st.top.isauto() || !st.bottom.isauto())
		return;
	z := Style->Len(Style->Lpx, 0.0, 0.0, nil);
	(right, bottom) := (st.dirrtl, 0);
	case st.wmode {
	Style->WMvrl or Style->WMsrl =>
		(right, bottom) = (1, st.dirrtl);
	Style->WMvlr =>
		(right, bottom) = (0, st.dirrtl);
	Style->WMslr =>
		(right, bottom) = (0, !st.dirrtl);
	}
	st = ref *st;
	if(st.xposed) {
		# laid out across (xpose): the physical sides as the
		# transposed style has them
		lr := st.wmode == Style->WMvlr || st.wmode == Style->WMslr;
		if(right != lr)
			st.top = z;
		else
			st.bottom = z;
		if(st.wmode == Style->WMslr)
			bottom = !bottom;	# (its lines run up the page: the frame's x the other way)
		if(bottom)
			st.right = z;
		else
			st.left = z;
	} else {
		if(right)
			st.right = z;
		else
			st.left = z;
		if(bottom)
			st.bottom = z;
		else
			st.top = z;
	}
	k.st = st;
}

layabs(l: ref L, a: ref Abs, cb: ref Box, pr: Rect)
{
	k := a.box;
	toplayer(k);
	st := k.st;
	cbr := pr;	# the containing block's padding box, a grid area's grid's
	sr := pr;	# the static position rectangle: the containing block's padding box, a grid area, or a flex or grid container's content box
	if(a.area != nil) {
		sr = *a.area;
		if(a.flexsp == 0 || a.flexsp == 4)
			pr = *a.area;	# a grid area is the containing block too
	}
	spa := a.area != nil && a.icb == nil && a.flexsp != 4;	# the static position is sr's start, the box aligned in sr
	cbw := pr.dx();
	cbh := pr.dy();
	# static position, in cb coordinates
	sx := a.sx;
	sy := a.sy;
	if(a.frag != nil && a.flexsp == 0 && (a.area == nil || a.icb != nil)) {
		sx = a.frag.x;
		# where it would have been on the line: the side it would
		# have grown to is the direction there, a left-to-right run
		# in a right-to-left block growing right (htb-rtl-rtl)
		a.rightedge = a.frag.level % 2;
	}
	if(spa) {
		sx = sr.min.x;	# a grid area or a flex or grid container: the static position is its start
		sy = sr.min.y;
	}
	for(p := a.sparent; p != nil && p != cb; p = p.parent) {
		sx += p.x;
		sy += p.y;
	}
	fromfrag := a.frag != nil && a.flexsp == 0 && (a.area == nil || a.icb != nil) && !spa;
	if(a.icb != nil && a.area != nil && (*a.area).dx() == 0 && (*a.area).dy() == 0)
		(sx, sy) = (a.area.min.x, a.area.min.y);	# an empty inline's: where it is, moved as it is (emptyicb)
	else if(a.icb != nil && !spa) {
		# the positioned inline boxes it is in move it with them, as
		# they move their content: where it would have been is in
		# them (vlr-ltr-ltr's cb, inset-block-start); a fragment's
		# place has their move across already
		for(p = k.parent; p != nil && p != cb && p.kind == Kinline; p = p.parent)
			if(p.st.position == Style->Prelative) {
				for(q := p.parent; q != nil && q.kind == Kinline; q = q.parent)
					;
				qh := -1;
				if(q != nil)
					qh = fixedh(q);
				(dx, dy) := reloffset(p, cb.w - hextra(cb), qh);
				if(!fromfrag)
					sx += dx;
				sy += dy;
			}
	}
	edges(k, cbw);
	lauto := st.left.kind == Style->Lauto;
	rauto := st.right.kind == Style->Lauto;
	tauto := st.top.kind == Style->Lauto;
	bauto := st.bottom.kind == Style->Lauto;
	left := res(st.left, cbw);
	right := res(st.right, cbw);
	top := res(st.top, cbh);
	bottom := res(st.bottom, cbh);
	mlauto := st.ml.kind == Style->Lauto;
	mrauto := st.mr.kind == Style->Lauto;
	if(mlauto)
		k.ml = 0;
	if(mrauto)
		k.mr = 0;
	w := specw(k, st.width, cbw);
	if(stretchkw(st.width)) {
		# stretch: what the insets leave, from the static position when both are auto
		avail := cbw;
		if(!lauto)
			avail -= left;
		if(!rauto)
			avail -= right;
		if(lauto && rauto)
			avail -= sx - pr.min.x;
		w = avail - k.ml - k.mr;
	}
	if(w < 0 && (lauto || rauto || st.aspect > 0.0 && !truereplaced(k)) && (sh := spech(k, st.height, cbh)) >= 0)
		w = transferred(k, sh);	# (with an aspect ratio its definite height sets its width, whatever the insets: aspect-ratio/abspos-006)
	else if(w < 0 && (lauto || rauto) && st.height.kind == Style->Lauto && st.aspect > 0.0 && !tauto && !bauto && !truereplaced(k)) {
		# its height from the vertical insets, its width from that through the ratio (aspect-ratio/abspos-004)
		edges(k, cbw);
		w = transferred(k, cbh - top - bottom - k.mt - k.mb);
	}
	if(w < 0 && truereplaced(k)) {
		# its own size, whatever the insets say (§10.3.8: an inset is
		# dropped instead); a form control is not replaced that way and stretches
		(rw, nil) := replacedsize(k, cbw, cbh);
		w = rw + hextra(k);
	} else if(w < 0) {
		# both insets set: the width is what they leave, except for a
		# table, whose auto width is always its own (CSS 2.1 §17.5.2);
		# auto margins then centre it (position-absolute-center-006)
		if(!lauto && !rauto && k.kind != Ktable)
			w = cbw - left - right - k.ml - k.mr;
		else {
			if((ih := spech(k, st.height, cbh)) >= 0) {
				# its height is known before its width: its children's
				# percentage heights see it while it is measured
				pcthbox = k;
				pcthval = ih - vextra(k);
			} else if(st.height.kind == Style->Lauto && !tauto && !bauto) {
				# as the insets settle it
				pcthbox = k;
				pcthval = cbh - top - bottom - k.mt - k.mb - vextra(k);
			}
			(osb, osh) := (stretchbox, stretchbh);
			if(k.orth != nil && st.height.kind == Style->Lauto && !tauto && !bauto)
				(stretchbox, stretchbh) = (k, cbh - top - bottom - k.mt - k.mb);	# its lines across that height (orthogonal-positioned-grid-items-016)
			(mn, mx) := intrinsic(k);
			(stretchbox, stretchbh) = (osb, osh);
			pcthbox = nil;
			avail := cbw - k.ml - k.mr;
			# a table's room is no more than the containing block's:
			# a negative inset does not widen it, as Blink has it
			# (absolute-tables-008, -009, -011)
			if(!lauto && (left > 0 || k.kind != Ktable))
				avail -= left;
			if(!rauto && (right > 0 || k.kind != Ktable))
				avail -= right;
			if(lauto && rauto && !spa) {
				# the static position is the left (or right) inset
				# (§10.3.7): shrink-to-fit in what it leaves, even
				# past the containing block (descendant-static-
				# position-001); a table, in no more than the
				# containing block has (absolute-tables-010)
				room := cbw - (sx - pr.min.x);
				if(a.rightedge)
					room = sx - pr.min.x;
				if(k.kind == Ktable && room > cbw)
					room = cbw;
				avail = room - k.ml - k.mr;
			} else if(lauto && rauto) {
				# aligned in its static position rectangle: the room is
				# from the rectangle's start to the containing block's
				# end, or the mirror, or for centre twice the distance
				# from its centre to the nearer edge (Align 3 §4.3;
				# position-absolute-center-001)
				ja := abspalign(st.justifyself);
				if(a.flexsp == 1 || a.flexsp == 2)
					ja = flexspalign(a, k, 1);
				else if(a.sparent.kind == Kgrid)
					ja = gridspalign(a, k, 1);
				case ja {
				Style->ALcenter =>
					c2 := sr.min.x + sr.max.x;
					room := c2 - 2*pr.min.x;
					if(2*pr.max.x - c2 < room)
						room = 2*pr.max.x - c2;
					avail = room - k.ml - k.mr;
				Style->ALend or Style->ALright =>
					avail = sr.max.x - pr.min.x - k.ml - k.mr;
				* =>
					avail = pr.max.x - sr.min.x - k.ml - k.mr;
				}
			}
			w = fit(mn, mx, avail + mgs(k)) - mgs(k);
			if(st.aspect > 0.0 && !truereplaced(k) && st.height.kind == Style->Lauto)
				w = ratiobound(k, w, cbh);	# its min- and max-height through the ratio (aspect-ratio/abspos-014)
		}
	}
	if(!truereplaced(k))
		w = transferw(k, w, cbh);	# min/max-height bound it through the ratio (aspect-ratio/abspos-008)
	k.w = clampw(k, w, cbw);
	x: int;
	if(!lauto && !rauto && (mlauto || mrauto)) {
		free := cbw - left - right - k.w;
		if(mlauto && mrauto) {
			k.ml = free/2;
			k.mr = free - k.ml;
			if(free < 0) {
				# not negative: the one at the direction's start is 0
				# and the other takes the overflow (§10.3.7)
				k.ml = 0;
				k.mr = free;
				if(cb != nil && cb.st.dirrtl) {	# the containing block's (abspos-non-replaced-width-margin-000)
					k.mr = 0;
					k.ml = free;
				}
			}
		} else if(mlauto)
			k.ml = free - k.mr;
		else
			k.mr = free - k.ml;
	}
	# placed by its right edge: its text from its unrounded width there,
	# as a right float's
	k.pfx = 0.0;
	if(lauto && (!rauto || a.rightedge))
		k.pfx = -boxfrac(k);
	# over-constrained, the inset at the containing block's end is
	# ignored: left in an rtl one (CSS 2.1 §10.3.7, §10.3.8;
	# absolute-replaced-width-071)
	if(!lauto && !(!rauto && cb != nil && cb.st.dirrtl))
		x = pr.min.x + left + k.ml;
	else if(!rauto)
		x = pr.max.x - right - k.mr - k.w;
	else {
		x = sx + k.ml;
		if(a.rightedge)
			x = sx - k.w - k.mr;
		# auto insets in a grid area: aligned in it as justify-self
		# says, normal being its start (Grid 2 §9, Position 3 §3.5);
		# safe keeps a box that overflows it at the start
		if(spa) {
			ja := abspalign(st.justifyself);
			jsafe := st.safe & 8;
			if(a.flexsp == 1 || a.flexsp == 2) {
				ja = flexspalign(a, k, 1);
				jsafe = flexspsafe(a, k, 1);
			} else if(a.sparent.kind == Kgrid)
				ja = gridspalign(a, k, 1);
			jover := jsafe && k.w + k.ml + k.mr > cbw && !(a.cb != nil && a.cb.orthcb);	# against the containing block, not the static rectangle (flex-abspos-align-self-safe-outer-cb-003)
			if(jover && (a.flexsp != 3 || a.garea != nil) && (a.sparent.kind != Kgrid || a.area == nil || a.flexsp == 3))
				ja = Style->ALstart;
			garea := a.flexsp == 0 && a.area != nil && a.sparent.kind == Kgrid;	# safe against the grid's padding box, not the area (grid-abspos-staticpos-align-self-safe-001)
			jsr := sr;
			if(garea && jsafe && k.w + k.ml + k.mr > cbr.dx()) {
				jsr = cbr;
				ja = Style->ALstart;
				if(a.sparent.st.dirrtl)
					ja = Style->ALend;
			}
			case ja {
			Style->ALstart or Style->ALleft =>
				x = jsr.min.x + k.ml;
			Style->ALend or Style->ALright =>
				x = jsr.max.x - k.mr - k.w;
			Style->ALcenter =>
				x = jsr.min.x + (jsr.dx() - k.w - k.ml - k.mr)/2 + k.ml;
			}
			# safe: not past the containing block's start either
			# (grid-abspos-staticpos-align-self-safe-outer-cb-001)
			if(jsafe && !garea && x - k.ml < pr.min.x && !(a.cb != nil && a.cb.orthcb))
				x = pr.min.x + k.ml;
		}
	}
	layblock(l, k, cbw, cbh, nil, 0, 0);
	h := k.h;
	# (a table is its content's height: auto margins centre it in what
	# the insets leave; position-absolute-center-007)
	if((st.height.kind == Style->Lauto && !truereplaced(k) && !(st.aspect > 0.0) && k.kind != Ktable || stretchkw(st.height)) && !tauto && !bauto) {
		# (an auto height with a ratio comes from the width: aspect-ratio/abspos-003)
		# the insets make it definite: laid out again at it, should its
		# content care (a flex container's items stretch to it:
		# web.dev's tabs, a nav at inset: 0, were their text's height)
		h = clamph(k, cbh - top - bottom - k.mt - k.mb, cbh);
		# a keyword max- or min-height is the content's height, as laid
		# out at auto (position-absolute-fit-content)
		if(kwsize(st.maxheight) && h > k.h)
			h = k.h;
		if(kwsize(st.minheight) && h < k.h)
			h = k.h;
		imposeh(l, k, h, cbw, cbh);
		# a min- or max-height moved it from what the insets leave:
		# the equation is solved again with that height, auto
		# margins taking the rest (§10.6.4; absolute-non-replaced-width-027)
		mta := st.mt.kind == Style->Lauto;
		mba := st.mb.kind == Style->Lauto;
		vfree := cbh - top - bottom - h - k.mt - k.mb;
		if(vfree != 0 && (mta || mba)) {
			if(mta && mba) {
				k.mt += vfree/2;
				k.mb += vfree - vfree/2;
			} else if(mta)
				k.mt += vfree;
			else
				k.mb += vfree;
		}
	} else if(stretchkw(st.height)) {
		avail := cbh;
		if(!tauto)
			avail -= top;
		if(!bauto)
			avail -= bottom;
		if(tauto && bauto)
			avail -= sy - pr.min.y;
		h = clamph(k, avail - k.mt - k.mb, cbh);
		imposeh(l, k, h, cbw, cbh);
	} else if(!tauto && !bauto && (st.mt.kind == Style->Lauto || st.mb.kind == Style->Lauto)) {
		# a definite or intrinsic (fit-content) height: auto margins
		# auto margins take what the insets and height leave (§10.6.4)
		free := cbh - top - bottom - h;
		if(st.mt.kind == Style->Lauto && st.mb.kind == Style->Lauto) {
			k.mt = free/2;
			k.mb = free - k.mt;
		} else if(st.mt.kind == Style->Lauto)
			k.mt = free - k.mb;
		else
			k.mb = free - k.mt;
	}
	y: int;
	if(!tauto)
		y = pr.min.y + top + k.mt;
	else if(!bauto)
		y = pr.max.y - bottom - k.mb - h;
	else {
		y = sy + k.mt;
		if(spa) {
			aa := abspalign(st.alignself);
			asafe := st.safe & 4;
			if(a.flexsp == 1 || a.flexsp == 2) {
				aa = flexspalign(a, k, 0);
				asafe = flexspsafe(a, k, 0);
			} else if(a.sparent.kind == Kgrid)
				aa = gridspalign(a, k, 0);
			aover := asafe && h + k.mt + k.mb > cbh && !(a.cb != nil && a.cb.orthcb);
			if(aover && (a.flexsp != 3 || a.garea != nil) && (a.sparent.kind != Kgrid || a.area == nil || a.flexsp == 3))
				aa = Style->ALstart;
			garea := a.flexsp == 0 && a.area != nil && a.sparent.kind == Kgrid;
			asr := sr;
			if(garea && asafe && h + k.mt + k.mb > cbr.dy()) {
				asr = cbr;
				aa = Style->ALstart;
			}
			case aa {
			Style->ALstart =>
				y = asr.min.y + k.mt;
			Style->ALend =>
				y = asr.max.y - k.mb - h;
			Style->ALcenter =>
				y = asr.min.y + (asr.dy() - h - k.mt - k.mb)/2 + k.mt;
			}
			if(asafe && !garea && y - k.mt < pr.min.y && !(a.cb != nil && a.cb.orthcb))
				y = pr.min.y + k.mt;
			else if(!asafe && (a.flexsp == 1 || a.flexsp == 2) && h + k.mt + k.mb <= cbh) {
				# the default overflow alignment: kept within the
				# containing block where it fits (Align 3 §4.4;
				# position-absolute-center-002)
				if(y + h + k.mb > pr.max.y)
					y = pr.max.y - k.mb - h;
				if(y - k.mt < pr.min.y)
					y = pr.min.y + k.mt;
			}
		}
	}
	k.x = x;
	k.y = y;
	for(pl := cb.pos; pl != nil; pl = tl pl)
		if(hd pl == k)
			break;
	if(pl == nil)
		cb.pos = k :: cb.pos;
	if(a.icb != nil)
		absicbs = (k, a.icb) :: absicbs;
	k.parent = cb;
}

# an absolutely positioned box's self-alignment: auto is normal, and
# stretch, with its insets auto, behaves as start
abspalign(a: int): int
{
	case a {
	Style->ALauto or Style->ALstretch =>
		return Style->ALnormal;
	}
	return a;
}

# ---- floats (CSS 2.2 §9.5) ----

# the band [left, right) free of floats between y0 and y1, within [x0, x1)
band(fc: ref Fctx, y0, y1, x0, x1: int): (int, int)
{
	if(fc == nil)
		return (x0, x1);
	for(l := fc.left; l != nil; l = tl l) {
		r := hd l;
		if(r.min.y < y1 && r.max.y > y0 && r.max.x > x0)
			x0 = r.max.x;
	}
	for(l = fc.right; l != nil; l = tl l) {
		r := hd l;
		if(r.min.y < y1 && r.max.y > y0 && r.min.x < x1)
			x1 = r.min.x;
	}
	return (x0, x1);
}

# the fraction of a pixel the left float bounding the band [y0, y1)
# at x0 ends past its edge: the line beside it starts there
bandfrac(fc: ref Fctx, y0, y1, x0: int): real
{
	if(fc == nil || fc.fr == nil)
		return 0.0;
	e: Rect;
	got := 0;
	for(l := fc.left; l != nil; l = tl l) {
		r := hd l;
		if(r.min.y < y1 && r.max.y > y0 && r.max.x > x0) {
			x0 = r.max.x;
			e = r;
			got = 1;
		}
	}
	if(!got)
		return 0.0;
	for(fl := fc.fr; fl != nil; fl = tl fl) {
		(r, d) := hd fl;
		if(r.eq(e))
			return d;
	}
	return 0.0;
}

# the same of the right float bounding the band at x1
bandfracr(fc: ref Fctx, y0, y1, x1: int): real
{
	if(fc == nil || fc.fr == nil)
		return 0.0;
	e: Rect;
	got := 0;
	for(l := fc.right; l != nil; l = tl l) {
		r := hd l;
		if(r.min.y < y1 && r.max.y > y0 && r.min.x < x1) {
			x1 = r.min.x;
			e = r;
			got = 1;
		}
	}
	if(!got)
		return 0.0;
	for(fl := fc.fr; fl != nil; fl = tl fl) {
		(r, d) := hd fl;
		if(r.eq(e))
			return d;
	}
	return 0.0;
}

# the lowest float bottom at or below y, above which a band is blocked
nextfloat(fc: ref Fctx, y: int): int
{
	n := -1;
	for(l := fc.left; l != nil; l = tl l)
		if((hd l).max.y > y && (n < 0 || (hd l).max.y < n))
			n = (hd l).max.y;
	for(l = fc.right; l != nil; l = tl l)
		if((hd l).max.y > y && (n < 0 || (hd l).max.y < n))
			n = (hd l).max.y;
	return n;
}

# a float of a side beside x0..x1 (left of x0, right of x1) in y0..y1
# a float of the side in [y0, y1) reaching to x (one of no width included)
floatat(fc: ref Fctx, left, y0, y1, x: int): int
{
	if(fc == nil)
		return 0;
	if(left) {
		for(l := fc.left; l != nil; l = tl l)
			if((hd l).min.y < y1 && (hd l).max.y > y0 && (hd l).max.x >= x && (hd l).min.x <= x)
				return 1;
	} else
		for(l := fc.right; l != nil; l = tl l)
			if((hd l).min.y < y1 && (hd l).max.y > y0 && (hd l).min.x <= x && (hd l).max.x >= x)
				return 1;
	return 0;
}

floatbeside(fc: ref Fctx, left, y0, y1, x0, x1: int): int
{
	if(left) {
		for(l := fc.left; l != nil; l = tl l)
			if((hd l).min.y < y1 && (hd l).max.y > y0 && (hd l).max.x <= x0)
				return 1;
	} else
		for(l := fc.right; l != nil; l = tl l)
			if((hd l).min.y < y1 && (hd l).max.y > y0 && (hd l).min.x >= x1)
				return 1;
	return 0;
}

clearance(fc: ref Fctx, side: int): int
{
	y := -1000000;
	if(fc == nil)
		return y;
	if(side == Style->Cleft || side == Style->Cboth)
		for(l := fc.left; l != nil; l = tl l)
			if((hd l).max.y > y)
				y = (hd l).max.y;
	if(side == Style->Cright || side == Style->Cboth)
		for(m := fc.right; m != nil; m = tl m)
			if((hd m).max.y > y)
				y = (hd m).max.y;
	return y;
}

floatbottom(fc: ref Fctx): int
{
	y := 0;
	for(l := fc.left; l != nil; l = tl l)
		if((hd l).max.y > y)
			y = (hd l).max.y;
	for(l = fc.right; l != nil; l = tl l)
		if((hd l).max.y > y)
			y = (hd l).max.y;
	return y;
}

# Lay out float k and place it at or below y in the content box
# [cx, cx+cw) of the block whose border box is at (ox, oy) in fc.
# A block's top margin collapsed with its first children's, as far as
# they adjoin (§8.3.1), before it is laid out: for clearance.
topmargin(k: ref Box, cw: int): Margin
{
	m := mval(k.mt);
	for(depth := 0; depth < 32; depth++) {
		if(k.bt != 0 || k.pt != 0 || isbfc(k) || haslines(k) || k.kind != Kblock)
			break;
		next: ref Box;
		for(i := 0; i < len k.kids; i++) {
			c := k.kids[i];
			if(isabs(c) || isfloat(c))
				continue;
			next = c;
			break;
		}
		if(next == nil || next.inl)
			break;
		edges(next, cw);
		m = collapse(m, mval(next.mt));
		k = next;
	}
	return m;
}

# a float's margin-box width, its edges and width set
floatwidth(k: ref Box, cw, ch: int): int
{
	edges(k, cw);
	w := specw(k, k.st.width, cw);
	wauto := w < 0;
	if(w < 0 && k.st.aspect > 0.0 && k.kind != Kreplaced && (sh := spech(k, k.st.height, ch)) >= 0)
		w = transferred(k, clamph(k, sh, ch));
	if(w < 0) {
		if(k.kind == Kreplaced) {
			(rw, nil) := replacedsize(k, cw, ch);
			w = rw + hextra(k);
		} else {
			# its percentage height, and those within it, are of the
			# containing block's height while it is measured
			# (intrinsic-percent-replaced-003, -006)
			opcth := pcth;
			pcth = ch;
			(mn, mx) := intrinsic(k);
			pcth = opcth;
			w = fit(mn, mx, cw) - mgs(k);
		}
	}
	if(k.st.ml.kind == Style->Lauto)
		k.ml = 0;
	if(k.st.mr.kind == Style->Lauto)
		k.mr = 0;
	if(wauto)
		w = transferw(k, w, ch);	# min/max-height bound an auto width through the ratio
	k.w = clampw(k, w, cw);
	return k.ml + k.w + k.mr;
}

# the fraction of a pixel a percentage width was truncated by
# (floorres), where the width is that one: none otherwise
pctwfrac(k: ref Box, cw: int): real
{
	v := k.st.width;
	if(v.kind != Style->Lpx || v.pct == 0.0 || cw < 0 || specw(k, v, cw) != k.w)
		return 0.0;
	return lu(v.resolve(real cw)) - real floorres(v, cw);
}

# x in Chromium's layout units: down to 1/64 px
lu(x: real): real
{
	return math->floor(x * 64.0) / 64.0;
}

placefloat(l: ref L, k: ref Box, fc: ref Fctx, cx, y, cw, ch, ox, oy: int)
{
	floatwidth(k, cw, ch);
	layblock(l, k, cw, ch, nil, 0, 0);	# % heights against a definite one
	mw := k.ml + k.w + k.mr;	# a table may have come out wider than specified
	mh := k.mt + k.h + k.mb;
	if(k.st.clear != Style->Cnone) {
		c := clearance(fc, k.st.clear);
		if(c > y)
			y = c;
	}
	# not above an earlier float
	fromfloat := 0;	# its top where a float's is or ends: from that true edge
	for(fl := fc.left; fl != nil; fl = tl fl)
		if((hd fl).min.y > y) {
			y = (hd fl).min.y;
			fromfloat = 1;
		}
	for(fl = fc.right; fl != nil; fl = tl fl)
		if((hd fl).min.y > y) {
			y = (hd fl).min.y;
			fromfloat = 1;
		}
	# a float wider than its containing block reaches past it, and must
	# not overlap other floats out there either (§9.5.1 rule 3)
	(bx0, bx1) := (cx, cx + cw);
	if(mw > cw) {
		if(k.st.float == Style->Fleft)
			bx1 = cx + mw;
		else
			bx0 = cx + cw - mw;
	}
	# a left float's width and its block's, unrounded, where they are
	# given in pixels: ten of 0.87em fit 8.7em (units-005)
	(tw, rfrac) := (real mw, 0.0);
	if(k.st.float == Style->Fleft && (wv := k.st.width).kind == Style->Lpx && wv.pct == 0.0 && specw(k, wv, cw) == k.w) {
		tw += lu(wv.px) + real (hextra(k) * !k.st.borderbox - k.w);
		if((p := k.parent) != nil && p.kind == Kblock && (pv := p.st.width).kind == Style->Lpx && pv.pct == 0.0 && !p.st.borderbox && p.w - hextra(p) == cw)
			rfrac = lu(pv.px) - real cw;
	}
	for(tries := 0; tries < 1000; tries++) {
		(lx, rx) := band(fc, y, y + nz1(mh), bx0, bx1);
		if((rx - lx >= mw || tw != real mw && rx == bx1 && real lx + bandfrac(fc, y, y + nz1(mh), bx0) + tw <= real rx + rfrac + 0.001 || (lx == bx0 && rx == bx1)) && (mw <= cw || !floatbeside(fc, k.st.float == Style->Fleft, y, y + nz1(mh), lx, rx)))
			break;	# one wider than its block sticks out only where no float of its side is beside it, outside the block too (§9.5.1 rule 7)
		n := nextfloat(fc, y);
		if(n < 0)
			break;
		y = n;
		fromfloat = 1;
	}
	(lx, rx) := band(fc, y, y + nz1(mh), bx0, bx1);
	# its true top: a float's it is beside, or the true bottom of the
	# one it is below, so that ten rows of 13.92px floats are 139.2px,
	# not 140 (units-005)
	ty := real y;
	if(fromfloat) {
		(tt, tb) := (0, 0);
		for(vl := fc.vf; vl != nil; vl = tl vl) {
			(vr, vt, vb) := hd vl;
			if(vr.min.y == y && !tt) {
				ty = real y + vt;
				tt = 1;
			} else if(vr.max.y == y && !tt && !tb) {
				ty = real y + vb;
				tb = 1;
			}
		}
	}
	tbot := ty + real mh + k.hf;
	by := y;	# where the band beside it was found
	if((ny := ir(ty)) >= y - 1 && ny <= y + 1)
		y = ny;
	r: Rect;
	dx := 0;
	if(k.st.float == Style->Fleft) {
		r = Rect((lx, y), (lx + mw, y + mh));
		# its text from the float before it, unrounded; the next from
		# its own edge unrounded
		k.pfx = bandfrac(fc, by, by + nz1(mh), bx0);
		# and its margins' fractions: its border box placed by the
		# fraction before it and its left margin's, rounded (floats-141)
		mlf := mfrac(k.st.ml, k.ml, cw);
		wf := pctwfrac(k, cw);
		if((d := k.pfx + boxfrac(k) + wf + mlf + mfrac(k.st.mr, k.mr, cw) + (tw - real mw)) != 0.0)
			fc.fr = (r, d) :: fc.fr;
		fc.left = r :: fc.left;
		dx = ir(k.pfx + mlf);
		# a percentage width truncated: its right edge where its true
		# one rounds, as Chromium snaps it (multi-line-wrap-with-column-reverse)
		if(wf != 0.0 && (sw := ir(k.pfx + mlf + real k.w + wf) - dx) != k.w) {
			k.w = sw;
			layblock(l, k, cw, ch, nil, 0, 0);
		} else if(wf == 0.0 && tw != real mw && (sw1 := ir(k.pfx + mlf + tw - real (k.ml + k.mr)) - dx) != k.w && (sw1 - k.w) * (sw1 - k.w) == 1) {
			k.w = sw1;	# so a width in pixels with a fraction (73.5px after one of 122.5px: flexbox-basic-fieldset-horiz-001-ref)
			layblock(l, k, cw, ch, nil, 0, 0);
		}
		k.pfx += mlf - real dx;
	} else {
		r = Rect((rx - mw, y), (rx, y + mh));
		# its unrounded width from the edge, or from the float before it
		# unrounded: its text that much further
		k.pfx = bandfracr(fc, by, by + nz1(mh), bx1) - boxfrac(k);
		if(k.pfx != 0.0)
			fc.fr = (r, k.pfx) :: fc.fr;
		fc.right = r :: fc.right;
	}
	if(ty != real y || tbot != real (y + mh))
		fc.vf = (r, ty - real y, tbot - real (y + mh)) :: fc.vf;
	k.x = r.min.x - ox + k.ml + dx;
	k.y = r.min.y - oy + k.mt;
	relative(k, cw, -1);
	# the inline boxes it is in move it with their content (CSS 2.2
	# §9.4.3), where it was placed staying its place for the line
	# (block-in-inline-relpos-002)
	for(p := k.parent; p != nil && p.kind == Kinline; p = p.parent)
		if(p.st.position == Style->Prelative) {
			(rx, ry) := reloffset(p, cw, -1);
			k.x += rx;
			k.y += ry;
		}
}




asblock(l: ref L, b: ref Box, cbw, cbh: int)
{
	k := b.kind;
	b.kind = Kblock;
	layblock(l, b, cbw, cbh, nil, 0, 0);
	b.kind = k;
}

haslines(b: ref Box): int
{
	if(b.kind != Kblock && b.kind != Kcell && b.kind != Kflex && b.kind != Kgrid && b.kind != Ktable && b.kind != Krow)
		return 0;
	for(i := 0; i < len b.kids; i++)
		if(b.kids[i].inl)
			return 1;
	return 0;
}

# a replaced element's natural size, turned if it is laid out across
natsize(b: ref Box): (int, int)
{
	(iw, ih) := (max(b.iw, 0), max(b.ih, 0));
	if(b.img != nil && iw == 0 && ih == 0 && !b.svg)
		(iw, ih) = (dp(b.img.r.dx()), dp(b.img.r.dy()));
	if(b.st != nil && b.st.xposed)
		return (ih, iw);
	return (iw, ih);
}

aspectn(b: ref Box): real
{
	(iw, ih) := natsize(b);
	return aspect(b, iw, ih);
}

# A replaced element's content size: (width, height).
# h, or the fraction it was rounded from while it is still that
hreal(h: int, hr: real): real
{
	if(ir(hr) == h)
		return hr;
	return real h;
}

replacedsize(b: ref Box, cbw, cbh: int): (int, int)
{
	if(b.orth != nil)
		return orthsize(b, cbw, cbh);
	iw := b.iw;
	ih := b.ih;
	if(b.img != nil && iw == 0 && ih == 0 && !b.svg) {
		iw = dp(b.img.r.dx());
		ih = dp(b.img.r.dy());
	}
	if(b.iw == 0 && b.img == nil && b.node != 0 && curdoc != nil &&
	   curdoc.nodes[b.node].tag == Dom->Tinput && textfield(curdoc, b.node)) {
		# a text field: its size attribute's characters (20 by
		# default) whatever it holds, as browsers measure them
		f := face(b.st);
		size := 20;
		if((sz := curdoc.attr(b.node, "size")) != nil && int sz > 0)
			size = int sz;
		iw = fieldwidth(f, size);
		ih = ir(lineheight(b.st, f));
	} else if(b.text != nil && b.iw == 0 && b.img == nil && b.node != 0) {
		# a form control or an image's alt text: size to the text (a
		# button's label exactly, as browsers have it; text a pixel
		# in from each side otherwise)
		f := face(b.st);
		iw = ir(f.width(b.text));
		if(!isbutton(b))
			iw += dp(2);
		ih = ir(lineheight(b.st, f));
	}
	st := b.st;
	if(st.xposed)
		(iw, ih) = (ih, iw);	# laid out across: its natural size turned
	cont := st.contain & Style->CTsize && !b.svg;
	if(cont) {
		# size containment: no natural size but contain-intrinsic-size's,
		# no natural ratio (Contain 2 §3.2; contain-intrinsic-size-020)
		(iw, ih) = (0, 0);
		if(st.cisw.kind == Style->Lpx)
			iw = ir(st.cisw.px);
		if(st.cish.kind == Style->Lpx)
			ih = ir(st.cish.px);
	}
	w := -1;
	h := -1;
	if((st.width.kind == Style->Lpx || st.width.kind == Style->Lcalc) && b != nowidth) {	# (measured for a keyword min or max: its width aside, replaced-min-width-min-content)
		if(!(cbw < 0 && st.width.pct != 0.0)) {
			w = res(st.width, cbw);
			if(st.borderbox)
				w -= hextra(b);
		}
	}
	if(st.height.kind == Style->Lpx && (st.height.pct == 0.0 || cbh >= 0) && b != asauto) {
		h = res(st.height, cbh);
		if(st.borderbox)
			h -= vextra(b);
	}
	else if(b == stretchbox && stretchbh >= 0)
		h = stretchbh - vextra(b);
	else if(st.height.kind == Style->Lstretch && cbh >= 0 && b != asauto && (sh := spech(b, st.height, cbh)) >= 0)
		h = max(0, sh - vextra(b));	# stretch in a definite height, its width through its ratio (intrinsic-percent-replaced-037)
	hr := real h;	# the height the ratio gives the width from: a fraction of a pixel as specified (image-fractional-height-with-wide-aspect-ratio)
	if(h >= 0 && st.height.kind == Style->Lpx && st.height.pct == 0.0 && !st.borderbox && b != asauto && ir(st.height.px) == h)
		hr = st.height.px;
	# a specified dimension is used as its min and max constrain it,
	# and the other follows the ratio from that (CSS 2.2 §10.4)
	if(h >= 0) {
		if((mh := spech(b, st.maxheight, cbh)) >= 0 && h > mh - vextra(b))
			h = mh - vextra(b);
		if((nh := spech(b, st.minheight, cbh)) >= 0 && h < nh - vextra(b))
			h = nh - vextra(b);
	}
	if(w >= 0) {
		if(st.maxwidth.kind != Style->Lnone && (mw := specw(b, st.maxwidth, cbw)) >= 0 && w > mw - hextra(b))
			w = mw - hextra(b);
		if((nw := specw(b, st.minwidth, cbw)) >= 0 && w < nw - hextra(b))
			w = nw - hextra(b);
	}
	ratio := aspect(b, iw, ih);
	if(h >= 0 && ratio > 0.0 && !cont && !b.svg &&
	   (st.maxheight.kind == Style->Lmax || st.maxheight.kind == Style->Lmin || st.maxheight.kind == Style->Lfit)) {
		# a max-height of a content keyword: the height its width, or
		# its natural width, gives through its ratio
		# (replaced-element-048; csswg-drafts#12333)
		bw := w;
		if(bw < 0)
			bw = iw;
		if((mh := ir(real bw / ratio)) < h) {
			h = mh;
			hr = real h;
		}
	}
	if(h >= 0 && ratio > 0.0 && !cont && !b.svg &&
	   (st.minheight.kind == Style->Lmax || st.minheight.kind == Style->Lmin || st.minheight.kind == Style->Lfit)) {
		# a min-height of one likewise (replaced-element-047)
		bw := w;
		if(bw < 0)
			bw = iw;
		if((nh := ir(real bw / ratio)) > h) {
			h = nh;
			hr = real h;
		}
	}
	if(cont) {
		ratio = st.aspect;
		if((ratio <= 0.0 || st.aspectauto) && (ar := attrratio(b)) > 0.0)
			ratio = ar;	# width and height attributes are aspect-ratio: auto w / h, whose fallback stands (canvas-contain-size)
	}
	if(b.svg) {
		# an SVG's dimensions (SVG 2 §8.6, CSS 2.2 §10.3.2, §10.6.2): its
		# own, a percentage of the containing block, a ratio alone
		# filling the containing block's width, else 300 by 150
		# (replaced-intrinsic-001..005)
		# a specified dimension and the ratio give the other first
		# (CSS 2.2 §10.3.2; replaced-elements-height-20)
		if(w < 0 && h >= 0 && ratio > 0.0)
			w = ir(hreal(h, hr) * ratio);
		if(h < 0 && w >= 0 && ratio > 0.0) {
			h = ir(real w / ratio);
			if(bbratio(b, ratio, iw, ih))
				h = ir(real (w + hextra(b)) / ratio) - vextra(b);
		}
		if(w < 0 && iw > 0)
			w = iw;
		if(h < 0 && ih > 0)
			h = ih;
		if(w < 0 && iw < 0)
			w = 0;	# a width of 0 (grid-item-no-aspect-ratio-stretch-4)
		if(h < 0 && ih < 0)
			h = 0;
		# a percentage width, and a ratio alone, fill the width the
		# containing block leaves after the box's padding and borders,
		# as browsers have it (replaced-intrinsic-003)
		if(w < 0 && b.ipw > 0.0 && cbw >= 0)
			w = ir(real (cbw - hextra(b)) * b.ipw / 100.0);
		if(h < 0 && b.iph > 0.0 && cbh >= 0)
			h = ir(real (cbh - vextra(b)) * b.iph / 100.0);
		if(w < 0 && h < 0 && ratio > 0.0 && cbw >= 0)
			w = max(cbw - hextra(b) - b.ml - b.mr, 0);	# its margins too (intrinsic-ratio-replaced-box-sizing)
		else if(w < 0 && h < 0 && ratio > 0.0 && cbw < 0 && b.ipw == 0.0 && st.width.kind == Style->Lauto)
			w = 0;	# measured, a ratio alone has no size to give (svg-intrinsic-size-006)
		if(w < 0) {
			if(h >= 0 && ratio > 0.0)
				w = ir(hreal(h, hr) * ratio);
			else
				w = 300;
		}
		if(h < 0) {
			if(ratio > 0.0 && bbratio(b, ratio, iw, ih))
				h = ir(real (w + hextra(b)) / ratio) - vextra(b);
			else if(ratio > 0.0)
				h = ir(real w / ratio);
			else
				h = 150;
		}
	} else if(w < 0 && h < 0) {
		w = iw;
		h = ih;
		if(ratio > 0.0 && st.aspect > 0.0 && iw > 0 && ih > 0) {
			# the natural size coerced to aspect-ratio's: its width,
			# and the height the ratio gives (Sizing 4 §5.1;
			# replaced-element-045, -046)
			if(bbratio(b, ratio, iw, ih))
				h = ir(real (w + hextra(b)) / ratio) - vextra(b);
			else
				h = ir(real w / ratio);
		}
	} else if(w < 0) {
		if(ratio > 0.0 && bbratio(b, ratio, iw, ih))
			w = ir(real (h + vextra(b)) * ratio) - hextra(b);
		else if(ratio > 0.0)
			w = ir(hreal(h, hr) * ratio);
		else
			w = iw;
		# a control is no replaced element: with aspect-ratio and
		# min-width auto, no narrower than its content (Sizing 4 §5.3;
		# aspect-ratio/select-element-001)
		if(st.aspect > 0.0 && w < iw && st.minwidth.kind == Style->Lauto && !truereplaced(b) && !isscroller(b))
			w = iw;
	} else if(h < 0) {
		if(ratio > 0.0 && bbratio(b, ratio, iw, ih))
			h = ir(real (w + hextra(b)) / ratio) - vextra(b);
		else if(ratio > 0.0)
			h = ir(real w / ratio);
		else
			h = ih;
	}
	if(w < 0)
		w = 0;
	if(h < 0)
		h = 0;
	if(ratio > 0.0 && w > 0) {
		# a keyword min or max height: the height the width gives
		# through the ratio (replaced-min-height-min-content)
		kh := ir(real w / ratio);
		if(kwsize(st.maxheight) && h > kh)
			h = kh;
		if(kwsize(st.minheight) && h < kh)
			h = kh;
	}
	(w0, h0) := (w, h);
	if(ratio > 0.0) {
		# min/max constraint violations with a ratio (CSS 2.2 §10.4's
		# table): a constrained dimension takes the other with it
		# (replaced-elements-max-height-20, -min-height-40); lengths
		# and percentages only (a keyword asks for the intrinsic size,
		# which is this).  A flex item's base size ignores its main
		# axis constraints, which clamp the flexed size later, but
		# takes the cross axis ones transferred through the ratio
		# (Flexbox §9.2; flex-aspect-ratio-img-row-007, -010,
		# flex-minimum-width-flex-items-009)
		fw := 1;	# the width constraints count
		fh := 1;
		if(b.parent != nil && b.parent.kind == Kflex) {
			if(b.parent.st.flexdir < 2)
				fw = 0;
			else
				fh = 0;
		}
		mw := -1;
		if(fw && plainlen(st.maxwidth) && (mw = specw(b, st.maxwidth, cbw)) >= 0)
			mw -= hextra(b);
		nw := 0;
		if(fw && plainlen(st.minwidth) && (nw = specw(b, st.minwidth, cbw)) >= 0)
			nw -= hextra(b);
		if(nw < 0)
			nw = 0;
		mh := -1;
		if(fh && plainlen(st.maxheight) && (mh = spech(b, st.maxheight, cbh)) >= 0)
			mh -= vextra(b);
		nh := 0;
		if(fh && plainlen(st.minheight) && (nh = spech(b, st.minheight, cbh)) >= 0)
			nh -= vextra(b);
		if(nh < 0)
			nh = 0;
		if(mw >= 0 && w > mw && mh >= 0 && h > mh) {
			if(real mw * real h <= real mh * real w) {
				w = mw;
				h = ir(real w / ratio);
				if(h < nh)
					h = nh;
			} else {
				h = mh;
				w = ir(hreal(h, hr) * ratio);
				if(w < nw)
					w = nw;
			}
		} else if(mw >= 0 && w > mw) {
			w = mw;
			h = ir(real w / ratio);
			if(h < nh)
				h = nh;
		} else if(mh >= 0 && h > mh) {
			h = mh;
			w = ir(hreal(h, hr) * ratio);
			if(w < nw)
				w = nw;
		} else if(w < nw && h < nh) {
			if(real nw * real nz1(h) <= real nh * real nz1(w)) {
				h = nh;
				w = ir(hreal(h, hr) * ratio);
				if(mw >= 0 && w > mw)
					w = mw;
			} else {
				w = nw;
				h = ir(real w / ratio);
				if(mh >= 0 && h > mh)
					h = mh;
			}
		} else if(w < nw) {
			w = nw;
			h = ir(real w / ratio);
			if(mh >= 0 && h > mh)
				h = mh;
		} else if(h < nh) {
			h = nh;
			w = ir(hreal(h, hr) * ratio);
			if(mw >= 0 && w > mw)
				w = mw;
		}
	}
	if(b != nowidth && ratio > 0.0 && h0 > 0 && st.height.kind != Style->Lauto && (st.minwidth.kind == Style->Lmax || st.minwidth.kind == Style->Lmin) &&
	   (st.maxwidth.kind == Style->Lpx || st.maxwidth.kind == Style->Lcalc)) {
		# a content keyword's min-width is its ratio's size, which the
		# max-width does not bound, and it wins over the max-width
		# (replaced-aspect-ratio-stretch-fit-003)
		nw := ir(hreal(h0, hr) * ratio);
		if(w < nw)
			(w, h) = (max(nw, w0), h0);
	}
	return (w, h);
}

# a length or a percentage, not a keyword
plainlen(l: Style->Len): int
{
	return l.kind == Style->Lpx || l.kind == Style->Lcalc;
}

# The image an <img> shows (HTML §4.8.4.3, reduced): a <source> of its
# <picture> whose type we decode and that has no media condition
# (media conditions are left to the <img> fallback, which pages make
# the small, safe choice), else its own srcset, else src.
layenv: ref Style->Env;

setenv(env: ref Style->Env)
{
	layenv = env;
}

# n CSS px in device pixels, for the environment's pixels to the px
# (Style->Env.dpr): the sizes below given in px (300 by 150, a
# checkbox's 13) are made for it as style's lengths are
dp(n: int): int
{
	if(layenv == nil || layenv.dpr <= 0.0)
		return n;
	return int (real n * layenv.dpr);
}

imgsrc(d: ref Doc, n: int): string
{
	p := d.nodes[n].parent;
	if(p != 0 && d.nodes[p].tag == Dom->Tpicture && d.nodes[p].ns == Dom->HTML)
		for(c := d.nodes[p].first; c != 0 && c != n; c = d.nodes[c].next) {
			nd := d.nodes[c];
			if(nd.kind != Dom->Element || nd.tag != Dom->Tsource)
				continue;
			if(d.hasattr(c, "media") && trimsp(d.attr(c, "media")) != "" &&
			   (layenv == nil || !style->mediamatch(css->tokenize(d.attr(c, "media")), layenv)))
				continue;	# a source for another viewport (apple.com's hero, by width and height)
			if(d.hasattr(c, "type") && !decodes(d.attr(c, "type")))
				continue;
			if((u := srcset(d.attr(c, "srcset"), slotwidth(d.attr(c, "sizes")))) != nil)
				return u;
		}
	if((u := srcset(d.attr(n, "srcset"), slotwidth(d.attr(n, "sizes")))) != nil)
		return u;
	return d.attr(n, "src");
}

# image types the engine decodes: not AVIF, which readavif recognises
# and refuses (no AV1 decoder), nor ICO, which nothing reads.  A
# <source> of either was taken and nothing shown: svelte.dev's hero
# is an AVIF source, then a WebP one
decodes(t: string): int
{
	case lower(trimsp(t)) {
	"image/png" or "image/jpeg" or "image/jpg" or "image/gif" or "image/webp" or
	"image/svg+xml" =>
		return 1;
	}
	return 0;
}

# The candidate of a srcset for a 1x display: among density
# descriptors the one nearest 1x; among width descriptors the
# narrowest that is at least slot wide (in device pixels), else the
# widest.
srcset(s: string, slot: int): string
{
	best := "";
	bestd := 0.0;
	bestw := 0;
	i := 0;
	while(i < len s) {
		while(i < len s && (isblank(s[i]) || s[i] == ','))
			i++;
		# the URL runs to white space; a URL may hold commas (data:),
		# so only trailing ones end the candidate
		j := i;
		while(j < len s && !isblank(s[j]))
			j++;
		if(j == i)
			break;
		u := s[i:j];
		i = j;
		d := 0.0;	# density
		w := 0;		# width
		ended := 0;
		while(len u > 0 && u[len u - 1] == ',') {
			u = u[0:len u - 1];
			ended = 1;
		}
		# the descriptors, up to the next comma
		for(; !ended; ) {
			while(i < len s && isblank(s[i]))
				i++;
			if(i >= len s || s[i] == ',') {
				if(i < len s)
					i++;
				break;
			}
			k := i;
			while(k < len s && !isblank(s[k]) && s[k] != ',')
				k++;
			desc := s[i:k];
			i = k;
			if(len desc > 1) {
				v := desc[0:len desc - 1];
				case desc[len desc - 1] {
				'x' =>	d = real v;
				'w' =>	w = int v;
				}
			}
		}
		if(w > 0) {
			if(bestw == 0 || bestw < slot && w > bestw || w >= slot && w < bestw) {
				best = u;
				bestw = w;
			}
		} else {
			if(d == 0.0)
				d = 1.0;
			dd := d - 1.0;
			if(dd < 0.0)
				dd = -dd;
			bd := bestd - 1.0;
			if(bd < 0.0)
				bd = -bd;
			if(best == "" || bestw == 0 && dd < bd) {
				best = u;
				bestd = d;
			}
		}
	}
	return best;
}

SRCSETW: con 1024;	# the width a w-descriptor candidate should cover, at most

# The width an image will be shown at, from its sizes attribute (HTML
# §4.8.4.2.2): the length of the first entry whose media condition
# holds, in device pixels; never more than SRCSETW, which is what was
# taken before sizes was read (a thumbnail shown 150px wide took a
# 1024px candidate, fetched and decoded at seven times its pixels).
# Without sizes, or with one not understood (auto among them), SRCSETW.
slotwidth(sizes: string): int
{
	if(trimsp(sizes) == "" || layenv == nil)
		return SRCSETW;
	toks := css->tokenize(sizes);
	st := 0;
	for(i := 0; i <= len toks; i++) {
		if(i < len toks && toks[i].kind != Css->Kcomma)
			continue;
		part := trimtoks(toks[st:i]);
		st = i + 1;
		if(len part == 0)
			continue;
		cond := trimtoks(part[0:len part - 1]);
		if(len cond > 0 && !style->mediamatch(cond, layenv))
			continue;
		v := sizelen(part[len part - 1]);
		if(v < 0.0)
			return SRCSETW;
		w := int v;	# (int rounds)
		if(w > SRCSETW)
			w = SRCSETW;
		if(w < 1)
			w = 1;
		return w;
	}
	return SRCSETW;
}

trimtoks(t: array of ref Css->Tok): array of ref Css->Tok
{
	a := 0;
	b := len t;
	while(a < b && t[a].kind == Css->Kws)
		a++;
	while(b > a && t[b-1].kind == Css->Kws)
		b--;
	return t[a:b];
}

# a sizes length in device pixels, or -1 for one not understood
sizelen(t: ref Css->Tok): real
{
	case t.kind {
	Css->Knumber =>
		if(t.n == 0.0)
			return 0.0;
	Css->Kdimension =>
		(ok, v) := unitlen(t.n, t.s);
		if(ok && v >= 0.0)
			return v;
	Css->Kfunction =>
		args := splitcomma(t.kids);
		case t.s {
		"calc" =>
			if(len args == 1)
				return sizecalc(args[0]);
		"min" or "max" =>
			r := -1.0;
			for(k := 0; k < len args; k++) {
				v := sizecalc(args[k]);
				if(v < 0.0)
					return -1.0;
				if(r < 0.0 || t.s == "min" && v < r || t.s == "max" && v > r)
					r = v;
			}
			return r;
		"clamp" =>
			if(len args == 3) {
				lo := sizecalc(args[0]);
				v := sizecalc(args[1]);
				hi := sizecalc(args[2]);
				if(lo < 0.0 || v < 0.0 || hi < 0.0)
					return -1.0;
				if(v > hi)
					v = hi;
				if(v < lo)
					v = lo;
				return v;
			}
		}
	}
	return -1.0;
}

splitcomma(t: array of ref Css->Tok): array of array of ref Css->Tok
{
	l: list of array of ref Css->Tok;
	n := 0;
	st := 0;
	for(i := 0; i <= len t; i++)
		if(i == len t || t[i].kind == Css->Kcomma) {
			l = trimtoks(t[st:i]) :: l;
			n++;
			st = i + 1;
		}
	a := array[n] of array of ref Css->Tok;
	for(; l != nil; l = tl l)
		a[--n] = hd l;
	return a;
}

# n of a unit, in device pixels: (understood, length)
unitlen(n: real, u: string): (int, real)
{
	dpr := layenv.dpr;
	if(dpr <= 0.0)
		dpr = 1.0;
	case u {
	"px" =>	return (1, n * dpr);
	"em" or "rem" =>	return (1, n * 16.0 * dpr);
	"vw" =>	return (1, n * real layenv.width / 100.0);
	"vh" =>	return (1, n * real layenv.height / 100.0);
	"vmin" =>
		m := layenv.width;
		if(layenv.height < m)
			m = layenv.height;
		return (1, n * real m / 100.0);
	"vmax" =>
		m := layenv.width;
		if(layenv.height > m)
			m = layenv.height;
		return (1, n * real m / 100.0);
	}
	return (0, 0.0);
}

# a calc() sum of products: lengths, numbers, + - * / and parentheses;
# -1 for anything else (a percentage has no basis here)
sizecalc(t: array of ref Css->Tok): real
{
	(v, i, ok) := sizesum(t, 0);
	if(!ok || i != len t || v < 0.0)
		return -1.0;
	return v;
}

sizesum(t: array of ref Css->Tok, i: int): (real, int, int)
{
	(v, j, ok) := sizeprod(t, i);
	while(ok) {
		while(j < len t && t[j].kind == Css->Kws)
			j++;
		if(j >= len t || t[j].kind != Css->Kdelim || t[j].s != "+" && t[j].s != "-")
			break;
		op := t[j].s;
		w: real;
		(w, j, ok) = sizeprod(t, j + 1);
		if(op == "+")
			v += w;
		else
			v -= w;
	}
	return (v, j, ok);
}

sizeprod(t: array of ref Css->Tok, i: int): (real, int, int)
{
	(v, j, ok) := sizeterm(t, i);
	while(ok) {
		while(j < len t && t[j].kind == Css->Kws)
			j++;
		if(j >= len t || t[j].kind != Css->Kdelim || t[j].s != "*" && t[j].s != "/")
			break;
		op := t[j].s;
		w: real;
		(w, j, ok) = sizeterm(t, j + 1);
		if(op == "*")
			v *= w;
		else if(w != 0.0)
			v /= w;
		else
			ok = 0;
	}
	return (v, j, ok);
}

sizeterm(t: array of ref Css->Tok, i: int): (real, int, int)
{
	while(i < len t && t[i].kind == Css->Kws)
		i++;
	if(i >= len t)
		return (0.0, i, 0);
	x := t[i];
	case x.kind {
	Css->Knumber =>
		return (x.n, i + 1, 1);
	Css->Kblock =>
		if(x.s == "(") {
			(v, j, ok) := sizesum(x.kids, 0);
			return (v, i + 1, ok && j == len x.kids);
		}
	Css->Kdimension =>
		(ok, v) := unitlen(x.n, x.s);
		return (v, i + 1, ok);
	Css->Kfunction =>
		v := sizelen(x);
		return (v, i + 1, v >= 0.0);
	}
	return (0.0, i, 0);
}

isblank(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

trimsp(s: string): string
{
	i := 0;
	while(i < len s && isblank(s[i]))
		i++;
	j := len s;
	while(j > i && isblank(s[j-1]))
		j--;
	return s[i:j];
}

# an <input> that takes typed text
# A text field's content width for size characters, as browsers
# have it: the font's average character width (OS/2 xAvgCharWidth,
# whole pixels) each, and the widest glyph's room (head's bounding box)
# less one average: DejaVu Sans at 13.333px, 20 characters, is 171px.
fieldwidth(f: ref Typeface, size: int): int
{
	(avg, bbox) := fonts->xmetrics(f);
	if(avg > 0.0 && bbox > 0.0) {
		a := ir(avg);
		return a * size + ir(bbox) - a;
	}
	return ir(real size * f.width("0")) + 2;
}

textfield(d: ref Doc, n: int): int
{
	case lower(d.attr(n, "type")) {
	"" or "text" or "search" or "email" or "url" or "tel" or "password" or "number" =>
		return 1;
	}
	return 0;
}

# the ratio a replaced box keeps: aspect-ratio, else its content's
# whether a replaced box's ratio is aspect-ratio's own, of its border
# box (box-sizing: border-box without auto taking a natural ratio:
# Sizing 4 §5.1; aspect-ratio/replaced-element-031)
bbratio(b: ref Box, ratio: real, iw, ih: int): int
{
	st := b.st;
	if(!st.borderbox || st.aspect <= 0.0 || ratio != st.aspect)
		return 0;
	return !(st.aspectauto && (b.svg && b.iratio > 0.0 || !b.svg && iw > 0 && ih > 0 && hasratio(b)));
}

aspect(b: ref Box, iw, ih: int): real
{
	ratio := b.st.aspect;
	if(ratio == 0.0 || b.st.aspectauto) {
		if(b.svg) {
			if(b.iratio > 0.0)
				ratio = b.iratio;	# a natural ratio; without one, auto's fallback stands (replaced-element-016)
		} else if(iw > 0 && ih > 0 && hasratio(b))
			ratio = real iw / real ih;
	}
	return ratio;
}

# a replaced box in CSS 2.2's sense (an image, video, canvas, frame,
# object or svg): one with its own size; a form control is a box of
# its own kind that stretches like a block
truereplaced(b: ref Box): int
{
	if(b.kind != Kreplaced)
		return 0;
	if(b.node == 0 || curdoc == nil)
		return 1;
	nd := curdoc.nodes[b.node];
	if(nd.ns == Dom->SVG)
		return 1;
	case nd.tag {
	Dom->Timg or Dom->Tvideo or Dom->Tcanvas or Dom->Tiframe or Dom->Tembed or Dom->Tobject =>
		return 1;
	}
	return 0;
}

# the default 300x150 of an iframe, embed or object, or of an svg with
# neither its dimensions nor a viewBox, is a size, not a ratio (CSS 2.2
# §10.3.2 gives them none); a canvas's bitmap has one
# an img's, canvas's or video's width and height attributes as the
# ratio they map to (HTML �15.4.3), 0 for none
attrratio(b: ref Box): real
{
	if(b.node == 0 || curdoc == nil)
		return 0.0;
	case curdoc.nodes[b.node].tag {
	Dom->Timg or Dom->Tcanvas or Dom->Tvideo =>
		w := real curdoc.attr(b.node, "width");
		h := real curdoc.attr(b.node, "height");
		if(w > 0.0 && h > 0.0)
			return w / h;
	}
	return 0.0;
}

hasratio(b: ref Box): int
{
	if(b.node == 0 || curdoc == nil)
		return 1;
	nd := curdoc.nodes[b.node];
	if(nd.ns == Dom->SVG)
		return curdoc.attr(b.node, "viewBox") != nil || curdoc.attr(b.node, "width") != nil && curdoc.attr(b.node, "height") != nil;
	case nd.tag {
	Dom->Tiframe or Dom->Tembed or Dom->Tobject =>
		return b.img != nil;
	Dom->Tinput =>
		return lower(curdoc.attr(b.node, "type")) == "image";	# a control's size is its text's, not a picture's shape
	Dom->Tselect =>
		return 0;
	}
	return 1;
}

# The content height of a replaced box whose height is auto, once its
# width is used: if min/max-width (or a flex or grid container) made
# the width other than what replacedsize chose, the height follows the
# ratio (CSS 2.2 §10.4), so an img { max-width: 100% } keeps its shape.
replfrac := 0.0;	# what replacedheight's rounding took off: its height in Chromium's fractions
replacedheight(b: ref Box, cbw, cbh: int): int
{
	replfrac = 0.0;
	(w, h) := replacedsize(b, cbw, cbh);
	cw := b.w - hextra(b);
	if(cw > 0) {
		(iw, ih) := natsize(b);
		ratio := aspect(b, iw, ih);
		if(ratio > 0.0) {
			e := real cw / ratio;
			if(cw != w || ir(e) == h) {
				replfrac = real ir(e * 64.0) / 64.0 - real ir(e);
				return ir(e);
			}
		}
	}
	return h;
}

# ---- intrinsic widths (CSS Sizing 3) ----

# (min-content, max-content) border-box widths, plus margins.
# The min- and max-content widths of b's margin box.  Measured once
# per layout: a nest of shrink-to-fit, flex and table contexts asks
# for the same box's widths at every level, and without the cache the
# text at the bottom is re-measured for each (exponentially in depth).
# The edges are part of the answer, so a change in them (percentages
# resolved against another width) measures again.
intrinsic(b: ref Box): (int, int)
{
	ex := hextra(b) + mgs(b) + (pcth + 1) * 131072;	# the height its percentages see is part of the answer
	if(b.igen == laygen && b.iex == ex && b != pcthbox && b != stretchbox)
		return (b.imn, b.imx);
	(mn, mx) := intrinsic1(b);
	# a keyword width is that size, whatever is inside
	wv := b.st.width;
	case wv.kind {
	Style->Lmax =>	mn = mx;
	Style->Lmin =>	mx = mn;
	Style->Lfit =>
		if(wv.px != 0.0 && wv.pct == 0.0) {
			# fit-content(<length>): min(max-content, max(min-content,
			# the length)) is its contribution either way
			# (Sizing 3 §4.1; fit-content-length-percentage-011)
			# the length the margin box's available space, as in specw
			a := ir(wv.px);
			if(a < mn)
				a = mn;
			if(a > mx)
				a = mx;
			mn = mx = a;
		}
	}
	if(b == pcthbox || b == stretchbox)
		return (mn, mx);	# its height imposed: not what the cache holds
	b.imn = mn;
	b.imx = mx;
	b.iex = ex;
	b.igen = laygen;
	return (mn, mx);
}

# What b contributes to the intrinsic size of its parent: its own
# widths, bounded by its min-width and max-width (CSS Sizing 3 §5.2).
# A box's own size ignores them (a flex base size is measured before
# the min and max are applied), so the two are kept apart.
contribution(b: ref Box): (int, int)
{
	(mn, mx) := intrinsic(b);
	st := b.st;
	mg := mgs(b);
	if(plainfit(st.minwidth) || plainfit(st.maxwidth)) {
		# min-width or max-width fit-content: under a min-content
		# constraint the content's min-content size, under a
		# max-content one its max-content size, whatever the width
		# (fit-content-min-inline-size, -max-inline-size)
		onw := nowidth;
		nowidth = b;
		(cn, cx) := intrinsic1(b);
		nowidth = onw;
		if(plainfit(st.minwidth)) {
			if(mn < cn)
				mn = cn;
			if(mx < cx)
				mx = cx;
		}
		if(plainfit(st.maxwidth)) {
			if(mn > cn)
				mn = cn;
			if(mx > cx)
				mx = cx;
		}
		if(mx < mn)
			mx = mn;
	}
	if(st.minwidth.kind == Style->Lpx && st.minwidth.pct == 0.0 || sizekw(st.minwidth) || stretchlen(st.minwidth)) {
		w := ir(st.minwidth.px) + mg;
		if(!st.borderbox)
			w += hextra(b);
		if(stretchlen(st.minwidth))
			w = specw(b, st.minwidth, -1) + mg;
		else if(sizekw(st.minwidth)) {
			# min-content, max-content, fit-content(<length>); a
			# percentage argument is cyclic here, and the clamp leaves
			# the min-content size (fit-content-length-percentage-012)
			v := st.minwidth;
			if(v.kind == Style->Lfit && v.pct != 0.0)
				v = Style->Len(Style->Lmin, 0.0, 0.0, nil);
			w = specw(b, v, -1) + mg;
		}
		if(mn < w)
			mn = w;
		if(mx < w)
			mx = w;
	}
	if(st.maxwidth.kind == Style->Lpx && st.maxwidth.pct == 0.0 || sizekw(st.maxwidth) || stretchlen(st.maxwidth)) {
		w := ir(st.maxwidth.px) + mg;
		if(!st.borderbox)
			w += hextra(b);
		if(stretchlen(st.maxwidth))
			w = specw(b, st.maxwidth, -1) + mg;
		else if(sizekw(st.maxwidth)) {
			# a cyclic percentage argument: as none, clamped to the
			# max-content size (fit-content-length-percentage-013)
			v := st.maxwidth;
			if(v.kind == Style->Lfit && v.pct != 0.0)
				v = Style->Len(Style->Lmax, 0.0, 0.0, nil);
			w = specw(b, v, -1) + mg;
		}
		if(mx > w)
			mx = w;
		# a table is never narrower than its minimum (CSS 2.2 §17.5.2)
		if(mn > w && b.kind != Ktable)
			mn = w;
		if(mx < mn)
			mx = mn;
	}
	return (mn, mx);
}

# fit-content with no argument
plainfit(l: Style->Len): int
{
	return l.kind == Style->Lfit && l.px == 0.0 && l.pct == 0.0;
}

kwsize(l: Style->Len): int
{
	return l.kind == Style->Lmin || l.kind == Style->Lmax || l.kind == Style->Lfit;
}

# an intrinsic sizing keyword that needs no containing block width
sizekw(l: Style->Len): int
{
	return l.kind == Style->Lmin || l.kind == Style->Lmax || l.kind == Style->Lfit && (l.px != 0.0 || l.pct != 0.0);
}

mcmeasure: ref Box;	# a multicol container whose content is being measured
nowidth: ref Box;	# being measured for its content's width: its width property is ignored

# a textarea's cols and rows (HTML §4.10.11: 20 and 2 by default)
textarea(b: ref Box): (int, int)
{
	if(b.node == 0 || curdoc == nil || curdoc.nodes[b.node].tag != Dom->Ttextarea || curdoc.nodes[b.node].ns != Dom->HTML)
		return (0, 0);
	cols := 20;
	rows := 2;
	if((s := curdoc.attr(b.node, "cols")) != nil && int s > 0)
		cols = int s;
	if((s = curdoc.attr(b.node, "rows")) != nil && int s > 0)
		rows = int s;
	return (cols, rows);
}

# A replaced box sized by a percentage (its width or max-width): its
# min-content contribution is zero (Sizing 3 §5.2.2), but not when it is
# measured for a flex item's automatic minimum, which is its content size
compressible(b: ref Box): int
{
	st := b.st;
	# (its inline size only: vertical, its width is its block size,
	# which is not; intrinsic-percent-replaced-029)
	return b.kind == Kreplaced && truereplaced(b) && b != nowidth && !vert(st.wmode) &&
		(st.width.kind == Style->Lpx && st.width.pct != 0.0 || st.maxwidth.kind == Style->Lpx && st.maxwidth.pct != 0.0);
}

intrinsic1(b: ref Box): (int, int)
{
	ex := hextra(b) + mgs(b);
	st := b.st;
	if(zlen(st.width) && b != nowidth) {
		# calc-size(): the basis's contributions through the calculation
		onw := nowidth;
		nowidth = b;
		(mn, mx) := intrinsic1(b);
		nowidth = onw;
		mg := mgs(b);
		case st.width.kind {
		Style->Lmin => mx = mn;
		Style->Lmax => mn = mx;
		}
		return (zapply(b, st.width, mn - mg) + mg, zapply(b, st.width, mx - mg) + mg);
	}
	(cols, nil) := textarea(b);
	if(cols > 0 && st.width.kind == Style->Lauto) {
		w := ir(real cols * face(st).width("0")) + ex;	# cols characters wide, whatever it holds
		return (w, w);
	}
	if(st.width.kind == Style->Lpx && st.width.pct == 0.0 && b != nowidth) {
		w := ir(st.width.px);
		if(!st.borderbox)
			w += hextra(b);
		if(compressible(b))
			return (ex, w + mgs(b));	# <img width=1024> under max-width: 95% (debian.org's carousel)
		if(b.kind == Ktable) {
			# never narrower than its minimum (CSS 2.2 §17.5.2; table-intrinsic-size-001)
			(tmn, nil) := tableintrinsic(b);
			if(tmn > w)
				w = tmn;
		}
		return (w + mgs(b), w + mgs(b));
	}
	if(st.width.kind == Style->Lstretch && st.width.e != nil && !exprpct(st.width.e) && b != nowidth) {
		w := res(Len(Style->Lcalc, 0.0, 0.0, st.width.e), 0);	# stretch(<length>): the margin box
		if(w < ex)
			w = ex;
		return (w, w);
	}
	if(st.contain & (Style->CTsize|Style->CTinlinesize)) {
		# size containment: as if empty, but for its explicit intrinsic
		# size (Contain 2 §4, Sizing 4 §5.1)
		w := 0;
		if(st.cisw.kind == Style->Lpx)
			w = ir(st.cisw.px);
		return (w + ex, w + ex);
	}
	if((st.aspect > 0.0 || truereplaced(b) && hasratio(b)) && st.height.kind == Style->Lauto && st.width.kind == Style->Lauto && b != noratio &&
	   (fp := b.parent) != nil && fp.kind == Kflex && fp.st.flexdir < 2 && !vert(fp.st.wmode) && !fp.st.flexwrap &&
	   flexstretched(b, fp.st) && (fh := defch(fp)) >= 0) {
		# a stretched item of a row flex container of a definite
		# height: that height, less its margins, is its own, and
		# transfers through the ratio (aspect-ratio-intrinsic-size-003,
		# -005: a percentage of a definite height; -006: an image's own)
		h := fh - b.mt - b.mb;
		if(h < 0)
			h = 0;
		h = clamph(b, h, pcth);
		w := -1;
		al := st.alignself;
		if(al == Style->ALauto)
			al = fp.st.alignitems;
		if(b.kind == Kreplaced && truereplaced(b) && al == Style->ALstretch) {
			# (stretch said, not normal: flexbox-flex-basis-content-001-ref's
			# canvas keeps its own width)
			(nw, nh) := replacedsize(b, -1, -1);
			if(nh - vextra(b) > 0)
				w = (h - vextra(b)) * (nw - hextra(b)) / (nh - vextra(b)) + hextra(b);
		} else if(b.kind != Kreplaced)
			w = transferred(b, h);
		if(w >= 0) {
			w += mgs(b);
			if(isscroller(b))
				return (mgs(b), w);
			return (w, w);
		}
	}
	if(b.kind == Kreplaced) {
		# a percentage height resolves against a definite containing
		# block height and transfers through the ratio (Sizing 3 §5.2.1)
		(w, nil) := replacedsize(b, -1, pcth);
		if(compressible(b))
			return (ex, w + ex);	# compressible: a percentage width's min-content contribution is zero (Sizing 3 §5.2.2), so an img { width: 100% } does not hold a grid column at its natural width (bbc.com/news); not when measured for a flex item's automatic minimum, its content size (flex-aspect-ratio-img-row-017)
		return (w + ex, w + ex);
	}
	if(st.aspect > 0.0 && st.height.kind == Style->Lpx && (st.height.pct == 0.0 || pcth >= 0) && b != noratio) {
		# transferred from its height (Sizing 4 §5.2.1), a percentage
		# one when its containing block's is definite (intrinsic-size-006);
		# a scroll container's min-content contribution is nothing (its
		# automatic minimum)
		h := spech(b, st.height, pcth);
		h = clamph(b, h, pcth);	# as used, within min-height and max-height
		w := transferred(b, h) + mgs(b);
		if(isscroller(b))
			return (mgs(b), w);
		return (w, w);
	}
	if(st.aspect > 0.0 && st.height.kind == Style->Lauto && st.width.kind == Style->Lauto && b != noratio && b.kind != Kreplaced &&
	   st.minheight.kind == Style->Lpx && (st.minheight.pct == 0.0 || pcth >= 0) && (nh := spech(b, st.minheight, pcth)) > 0) {
		# an auto height's min-height, transferred through the ratio,
		# is a minimum of its width: its contributions are no less
		# (Sizing 4 §5.2.1; block-aspect-ratio-028)
		noratio = b;
		(mn, mx) := intrinsic1(b);
		noratio = nil;
		if((nw := ratiow(b, nh)) >= 0) {
			nw += mgs(b);
			if(mn < nw)
				mn = nw;
			if(mx < nw)
				mx = nw;
		}
		return (mn, mx);
	}
	if(b.kind == Ktable) {
		(tmn, tmx) := tableintrinsic(b);
		return (tmn + mgs(b), tmx + mgs(b));
	}
	if(b.kind == Kblock && ismc0(b) && b != mcmeasure) {
		# a multicol container (Multicol 1 §3.4, as Chrome sizes it):
		# its min-content size the smaller of its column-width and its
		# content's, or with no column-width that many columns of its
		# content's and the gaps; its max-content size that many columns,
		# each the larger of the column-width and its content's, and the
		# gaps: a multicol shrink-wrapped in a flex item was one column
		# wide (column-grid-lanes-container-baseline-*'s references)
		omm := mcmeasure;
		mcmeasure = b;
		(cmn, cmx) := intrinsic1(b);
		mcmeasure = omm;
		cmn -= ex;
		cmx -= ex;
		n := st.colcount;
		if(n < 1)
			n = 1;
		g := ir(st.fontsize);
		if(st.colgap.kind != Style->Lnormal)
			g = res(st.colgap, 0);
		if(g < 0)
			g = 0;
		if(st.colwidth.kind == Style->Lpx) {
			cw := res(st.colwidth, 0);
			if(cw < 1)
				cw = 1;
			if(cmn > cw)
				cmn = cw;
			if(cmx < cw)
				cmx = cw;
		} else
			cmn = cmn * n + g * (n - 1);
		cmx = cmx * n + g * (n - 1);
		if(cmx < cmn)
			cmx = cmn;
		return (cmn + ex, cmx + ex);
	}
	if(islanes(b)) {
		(lmn, lmx) := lanesintrinsic(b);
		return (lmn + ex, lmx + ex);
	}
	if(b.kind == Kgrid && (st.gridcols != nil || st.autoflow & 1 || !issubgrid(b, 1) && implicitcols(b))) {
		# the columns add up: a fixed one is its size, any other is
		# the largest contribution of the items placed in it (the
		# items taken in order, one per column, as auto-placement
		# would put them without spans); flowing by column without
		# a template, each item gets an implicit column of its own
		gap := 0;
		if(st.colgap.kind != Style->Lnormal)
			gap = res(st.colgap, 0);
		cols: array of ref Track;
		names: array of list of string;
		rcap := -1;
		if(st.maxwidth.kind == Style->Lpx || st.maxwidth.kind == Style->Lcalc)
			rcap = specw(b, st.maxwidth, -1) - hextra(b);
		if(repfloor(b, 1, pcth) <= 0 && rcap > 0)
			(cols, names) = tracks(st.gridcols, rcap, gap);	# an auto repeat as many times as the max size holds (§7.2.3.2; grid-auto-fit-intrinsic-collapsed-001)
		else
			(cols, names) = tracksmin(st.gridcols, 0, gap, repfloor(b, 1, pcth));
		kcol := array[len b.kids] of {* => -1};	# the column each item starts in
		cused := array[len cols] of {* => 0};	# the columns an item takes: an auto-fit one no item takes collapses
		gfrspans: list of (int, int, int);	# items spanning fr columns
		gspans: list of (int, int, int, int);	# items spanning other columns
		gbase: list of (int, int, int, int, int, int);	# items aligned by baselines in a column: its column, group, offset, contributions
		if(len cols == 0 && st.autoflow & 1) {
			# flowing by column with no template: as many implicit
			# columns as placing the items down the rows takes (an
			# item given a row takes the first free cell in it); as
			# many rows as the template has, at least (the items
			# fill each column's explicit rows before the next)
			nrows := 1;
			if(issubgrid(b, 0)) {
				# its rows are the ones it spans in its parent
				# (standalone-axis-size-007)
				(r0, r1) := gridspan(st.rowstart, st.rowend, nil, 0, nil, 0);
				nrows = spanof(r0, r1, st.rowstart, st.rowend);
			} else if(st.gridrows != nil) {
				(rt, nil) := tracksmin(st.gridrows, 0, 0, repfloor(b, 0, pcth));
				if(len rt > nrows)
					nrows = len rt;
			}
			for(i := 0; i < len b.kids; i++) {
				k := b.kids[i];
				if(isabs(k))
					continue;
				(r0, r1) := gridspan(k.st.rowstart, k.st.rowend, nil, 0, nil, 0);
				rs := spanof(r0, r1, k.st.rowstart, k.st.rowend);
				if(r1 > nrows)
					nrows = r1;
				if(rs > nrows)
					nrows = rs;
			}
			occ := ref Occ(array[0] of array of byte, 0);
			ncols := 0;
			cc := 0;
			cr := 0;
			for(i = 0; i < len b.kids; i++) {
				k := b.kids[i];
				if(isabs(k))
					continue;
				(r0, r1) := gridspan(k.st.rowstart, k.st.rowend, nil, 0, nil, 0);
				rs := spanof(r0, r1, k.st.rowstart, k.st.rowend);
				(c0, c1) := gridspan(k.st.colstart, k.st.colend, nil, 0, nil, 1);
				cs := spanof(c0, c1, k.st.colstart, k.st.colend);
				c := 0;
				if(c0 >= 0 && r0 >= 0) {
					# placed in both: its own cell (an implicit column
					# of a grid with no column template)
					c = c0;
					occ.mark(r0, r1, c, c + cs);
				} else if(c0 >= 0) {
					# its column given: the first free rows in it
					c = c0;
					r := 0;
					while(r + rs <= nrows && !occ.free(r, r + rs, c, c + cs))
						r++;
					occ.mark(r, r + rs, c, c + cs);
				} else if(r0 >= 0) {
					while(!occ.free(r0, r1, c, c + cs))
						c++;
					occ.mark(r0, r1, c, c + cs);
				} else {
					c = cc;
					r := cr;
					for(;;) {
						if(r + rs > nrows) {
							r = 0;
							c++;
							continue;
						}
						if(occ.free(r, r + rs, c, c + cs))
							break;
						r++;
					}
					occ.mark(r, r + rs, c, c + cs);
					cc = c;
					cr = r + rs;
				}
				kcol[i] = c;
				if(c + cs > ncols)
					ncols = c + cs;
			}
			cols = growtracks(cols, ncols, st.autocols, 0);
		} else if(len cols == 0 && !issubgrid(b, 1)) {
			# no column template, flowing by row: the implicit
			# columns the items' lines name, or as many as the
			# widest span (an item at 3 / span 4 makes six;
			# subgrid repeat-auto-fill-001)
			ncols := 0;
			for(i := 0; i < len b.kids; i++) {
				k := b.kids[i];
				if(isabs(k))
					continue;
				(c0, c1) := gridspan(k.st.colstart, k.st.colend, nil, 0, nil, 1);
				cs := spanof(c0, c1, k.st.colstart, k.st.colend);
				e := cs;
				if(c0 >= 0)
					e = c0 + cs;
				if(e > ncols)
					ncols = e;
			}
			if(ncols > 0)
				cols = growtracks(cols, ncols, st.autocols, 0);
		} else if(len cols > 0 && (!(st.autoflow & 1) || st.gridrows != nil) && !issubgrid(b, 0) && !issubgrid(b, 1) && !subgridkids(b)) {
			# each item where auto-placement puts it, past the cells
			# that items spanning rows hold (grid-lanes cols-003-mix1-ref),
			# down the rows when flowing by column (rows-003-mix1-ref)
			(rws, rnames) := tracksmin(st.gridrows, 0, 0, repfloor(b, 0, pcth));
			ars := areas(st.gridareas);
			(cn, rn) := (names, rnames);
			if(ars != nil) {
				cn = areanames(names, ars, 1);
				rn = areanames(rnames, ars, 0);
			}
			(gis, ncols, nil) := gridplace(b, len cols, len rws, cn, rn, ars);
			if(ncols > len cols)
				cols = growtracks(cols, ncols, st.autocols, 0);
			for(j := 0; j < len gis; j++)
				for(i := 0; i < len b.kids; i++)
					if(b.kids[i] == gis[j].box) {
						kcol[i] = gis[j].c0;
						break;
					}
		}
		if(len cols > 0) {
			cmn := array[len cols] of {* => 0};
			cmx := array[len cols] of {* => 0};
			fmn := array[len cols] of {* => 0};	# spans over fr columns: min-content alone
			c := 0;
			gbh := definiteh(b);	# (before its items set stretchbox)
			for(i := 0; i < len b.kids; i++) {
				k := b.kids[i];
				if(isabs(k))
					continue;
				edges(k, 0);
				kp := pcth;
				if((ra := kidrowareah(b, k, -1, gbh)) >= 0)
					{
				pcth = ra;
				if(gridstretchy(b, k) || gridstretchgrid(b, k))
					(stretchbox, stretchbh) = (k, ra - k.mt - k.mb);
			}
				(kmn, kmx) := contribution(k);
				pcth = kp;
			stretchbox = nil;
				(a0, a1) := gridspan(k.st.colstart, k.st.colend, names, len cols, nil, 1);
				span := spanof(a0, a1, k.st.colstart, k.st.colend);
				if(span > len cols)
					span = len cols;
				if(kcol[i] >= 0)
					a0 = kcol[i];
				else if(a0 < 0) {
					if(c + span > len cols)
						c = 0;
					a0 = c;
				}
				if(a0 + span > len cols)
					a0 = len cols - span;
				for(cu := a0; cu < a0 + span; cu++)
					if(cu >= 0 && cu < len cused)
						cused[cu] = 1;
				if(st.margintrim != 0) {
					# margin-trim: the margins at the grid's edges are not part of the contribution (grid-inline)
					tr := 0;
					if(a0 == 0 && st.margintrim & 4) tr += k.ml;
					if(a0 + span == len cols && st.margintrim & 8) tr += k.mr;
					kmn -= tr;
					kmx -= tr;
				}
				# an auto minimum takes the item's minimum contribution,
				# as laying the grid out does: its min-width where it has
				# one, and a scroll container's automatic minimum is zero
				# (§6.6).  Bootstrap's docs: .bd-content { min-width: 1px }
				# beside the page's contents in a 4fr 1fr grid, itself in
				# 1fr 5fr; a 1399px line of code took the grid's
				# min-content past the row and the sidebar was 4px wide
				if((span == 1 && cols[a0].lo.kind == Tauto || autofixed(cols, a0, a0 + span)) && k.st.width.kind == Style->Lauto && !issubgrid(k, 1)) {
					if(k.st.minwidth.kind == Style->Lpx || k.st.minwidth.kind == Style->Lcalc) {
						m := specw(k, k.st.minwidth, -1);
						if(m < hextra(k))
							m = hextra(k);
						if(m + mgs(k) < kmn)
							kmn = m + mgs(k);
					} else if(k.st.minwidth.kind == Style->Lauto && isscroller(k))
						kmn = mgs(k) + hextra(k);
					else if(span == 1 && cols[a0].lo.kind == Tauto && cols[a0].hi.kind == Tfixed &&
					   kmn > int cols[a0].hi.v && k.st.minwidth.kind == Style->Lauto && seethrough(k.st.overflowx) &&
					   (!(k.kind == Kreplaced && hasratio(k) || k.st.aspect > 0.0) || rowsautofixed(b)))
						kmn = max(int cols[a0].hi.v, mgs(k) + hextra(k));	# clamped by a fixed max track size (§6.6), as laying out does (an item with a ratio only if its rows are clamped too: its height, through the ratio, is a minimum; column-item-minmax-img-002-ref)
				}
				if(issubgrid(k, 1) && (k.st.width.kind != Style->Lauto || !issubgrid(b, 1))) {
					# a subgrid stands aside for its items, in the
					# columns they take (Grid 2 §9.5; its width is
					# not its contribution: contribution-size-flex-tracks-001)
					(r0, r1) := gridspan(k.st.rowstart, k.st.rowend, nil, 0, nil, 0);
					rs := spanof(r0, r1, k.st.rowstart, k.st.rowend);
					sg := ref Gi(k, 0, rs, a0, a0 + span, 0, 0, 0, 0);
					for(sl := subitems(k, sg, 1, gap); sl != nil; sl = tl sl) {
						v := hd sl;
						if(isabs(v.box))
							continue;
						(vmn, vmx) := (0, 0);
						if(!v.empty) {
							edges(v.box, 0);
							(vmn, vmx) = contribution(v.box);
						}
						if(v.c1 - v.c0 > 1 && !anyfr(cols, v.c0, v.c1))
							gspans = (v.c0, v.c1, vmn + v.extra, vmx + v.extra) :: gspans;	# by span, after the single ones (auto-track-sizing-004)
						else
							spreadspan(cols, cmn, cmx, v.c0, v.c1, vmn + v.extra, vmx + v.extra, gap);
					}
				} else if(span > 1 && anyfr(cols, a0, a0 + span)) {
					spreadspan(cols, fmn, cmx, a0, a0 + span, kmn, 0, gap);
					gfrspans = (a0, a0 + span, kmx) :: gfrspans;	# (lanesfr)
				} else if(span > 1)
					gspans = (a0, a0 + span, kmn, kmx) :: gspans;	# after the single ones (Grid 11.5)
				else if(!st.dirrtl && (bs := colbaseside(ref Gi(k, 0, 1, a0, a0 + 1, 0, 0, 0, 0), st)) != 0 &&
				   (bo := colbaseoff(k, st.xposed, kmx - k.ml - k.mr)) >= 0) {
					# its column given what it lacks of its baseline group's
					if(bs == 2)
						bo = k.ml + k.orth.h + hextra(k) + k.mr - bo;
					gbase = (a0, bs, bo, kmn, kmx, k.orth != nil || st.xposed) :: gbase;
				} else
					spreadspan(cols, cmn, cmx, a0, a0 + span, kmn, kmx, gap);
				c = (a0 + span) % len cols;
			}
			bmx := array[2 * len cols] of {* => -1};
			breal := array[2 * len cols] of {* => 0};
			for(bl := gbase; bl != nil; bl = tl bl) {
				(a0, bs, bo, nil, nil, re) := hd bl;
				if(bo > bmx[2*a0 + bs - 1])
					bmx[2*a0 + bs - 1] = bo;
				breal[2*a0 + bs - 1] |= re;
			}
			for(bl = gbase; bl != nil; bl = tl bl) {
				(a0, bs, bo, kmn, kmx, nil) := hd bl;
				sh := bmx[2*a0 + bs - 1] - bo;
				if(!breal[2*a0 + bs - 1])
					sh = 0;
				spreadspan(cols, cmn, cmx, a0, a0 + 1, kmn + sh, kmx + sh, gap);
			}
			# under a min-content constraint a track is its base size:
			# its minimum sizing function when that is a length,
			# whatever its items (minmax(0, 1fr) is 0, and an fr's
			# flex fraction is zero there, §12.7.1); the items' only
			# when it is intrinsic.  Tailwind's hero, in an auto
			# column beside a grid of 30 minmax(0, 1fr) columns
			# holding a 1536px carousel, was laid out 4017px wide
			wmn := gap * (len cols - 1) + ex;
			wmx := wmn;
			# under a max-content constraint the fr tracks share one
			# size, the largest of their items' contributions per flex
			# factor (§12.7.1): Notion's two buttons in 1fr 1fr at
			# max-content were split their sum, and the wider wrapped
			growspans(cols, cmn, cmx, gspans, gap);
			lanesfr(cols, cmx, gfrspans, gap);
			ncol := len cols;
			for(i = 0; i < len cols; i++) {
				tr := cols[i];
				if(tr.fit == 1 && i < len cused && !cused[i] && ncol > 1) {
					# an auto-fit track no item takes: no size, and its
					# gutters join (grid-auto-fit-intrinsic-collapsed-001)
					ncol--;
					wmn -= gap;
					wmx -= gap;
					continue;
				}
				mn := cmn[i];
				if(tr.lo.kind == Tfixed)
					mn = int tr.lo.v;
				else if(tr.lo.kind == Tmax && cmx[i] > mn)
					mn = cmx[i];	# a max-content minimum, under a min-content constraint too (grid-lanes cols-003-mix1-ref)
				x := cmx[i];
				case tr.hi.kind {
				Tfixed =>
					x = int tr.hi.v;	# grown to its limit, and no further
				Tfit =>
					if(x > int tr.hi.v)
						x = int tr.hi.v;	# fit-content: no wider than its argument
				}
				if(x < mn)
					x = mn;
				wmn += max(mn, fmn[i]);
				wmx += x;
			}
			return (wmn, wmx);
		}
	}
	mn := 0;
	mx := 0;
	opcth := pcth;
	pcth = definiteh(b);
	if(haslines(b) || b.kind == Kinline) {
		(mn, mx) = inlineintrinsic(b);
	} else if(b.kind == Kflex && b.st.flexdir < 2 || b.kind == Krow) {
		# a row: maxima add up, with the gaps between
		rf := 0.0;	# what they were rounded by
		kmxs: list of int;
		nin := 0;	# the items: an absolute has no gap beside it (flexbox-gap-position-absolute)
		for(ni := 0; ni < len b.kids; ni++)
			if(!isabs(b.kids[ni]))
				nin++;
		if(b.kind == Kflex && b.st.colgap.kind != Style->Lnormal && nin > 1) {
			g := res(b.st.colgap, 0) * (nin - 1);
			mx += g;
			if(b.st.flexwrap == 0)
				mn += g;
		}
		for(i := 0; i < len b.kids; i++) {
			k := b.kids[i];
			if(isabs(k) || b.kind == Kflex && k.st.visibility == Style->Vcollapse)
				continue;	# out of flow, or a strut: no part of its parent's width
			edges(k, 0);
			if(b.kind == Kflex && pcth >= 0 && b.st.flexwrap == 0 && stretched(b, k)) {
				# a stretched item is as tall as the line: its
				# percentage heights see that while it is measured
				pcthbox = k;
				pcthval = pcth - k.mt - k.mb - vextra(k);
			}
			(osb, osh) := (stretchbox, stretchbh);
			if(b.kind == Kflex && pcth >= 0 && b.st.flexwrap == 0 && k.orth != nil && stretched(b, k) && k.st.height.kind == Style->Lauto)
				(stretchbox, stretchbh) = (k, pcth - k.mt - k.mb);	# an orthogonal item's lines as long as the line is tall (row-explicit-placement-008-ref)
			(kmn, kmx) := contribution(k);
			(stretchbox, stretchbh) = (osb, osh);
			pcthbox = nil;
			if(b.kind == Kflex && k.st.basis.kind == Style->Lpx && k.st.basis.pct == 0.0) {
				# a definite flex base size holds an item that cannot
				# grow to at most it, one that cannot shrink to at
				# least it (Flexbox §9.9.1; gap-019)
				fb := ir(k.st.basis.px);
				if(k.st.borderbox)
					fb = max(fb, hextra(k));
				else
					fb += hextra(k);
				fb += k.ml + k.mr;
				# its minimum: an automatic one its min-content (row-006)
				lb := 0;
				if(k.st.minwidth.kind == Style->Lauto && !isscroller(k))
					lb = kmn;
				else if((nw := specw(k, k.st.minwidth, -1)) >= 0)
					lb = nw + k.ml + k.mr;
				cap := max(fb, lb);
				if(k.st.grow == 0.0 && kmx > cap)
					kmx = cap;
				if(k.st.shrink == 0.0 && kmx < fb)
					kmx = fb;
				if(k.st.grow == 0.0 && kmn > cap)
					kmn = cap;
				if(k.st.shrink == 0.0 && kmn < fb)
					kmn = fb;
				# and its min and max sizes hold that (row-007)
				if(k.st.maxwidth.kind != Style->Lnone && (mw := specw(k, k.st.maxwidth, -1)) >= 0) {
					mw += k.ml + k.mr;
					if(kmx > mw)
						kmx = mw;
					if(kmn > mw)
						kmn = mw;
				}
			}
			kmxs = kmx :: kmxs;
			if(b.st.flexwrap != 0) {
				if(kmn > mn)
					mn = kmn;
			} else
				mn += kmn;
			mx += kmx;
			rf += kidfrac(k, kmx);
		}
		# balanced into flex-line-count lines, at least: as wide as the
		# longest line of the narrowest such balance (Flexbox 2 §6.1)
		if(b.kind == Kflex && b.st.flexbalance && b.st.flexwrap != 0 && b.st.flexlines > 1 && len kmxs <= Maxbalanceitems) {
			g := 0;
			if(b.st.colgap.kind != Style->Lnormal)
				g = res(b.st.colgap, 0);
			mx = narrowestlines(kmxs, g, b.st.flexlines);
			rf = 0.0;
		}
		# unrounded, as the items are placed along it (layflex's acc)
		if(b.kind == Kflex && rf != 0.0) {
			# (where that rounds to another width, kept all the same:
			# a reversed row is packed from where its items end
			# unrounded; nothing else takes it, as it is not cw)
			b.fmx = real mx + rf;
			b.fgen = laygen;
		}
	} else if(b.kind == Kflex && b.st.flexbalance && b.st.flexwrap != 0 && b.st.flexlines > 1 &&
	   len b.kids <= Maxbalanceitems) {
		# a balanced column flex container: its items in flex-line-count
		# columns as short as they can be, the columns' widths added
		# (Flexbox 2 §6.1)
		rg := 0;
		if(b.st.rowgap.kind != Style->Lnormal)
			rg = res(b.st.rowgap, 0);
		cg := 0;
		if(b.st.colgap.kind != Style->Lnormal)
			cg = res(b.st.colgap, 0);
		hl: list of int;
		ha := array[len b.kids] of int;
		wa := array[len b.kids] of int;
		na := 0;
		for(i := 0; i < len b.kids; i++) {
			k := b.kids[i];
			if(isabs(k))
				continue;
			edges(k, 0);
			(kmn, kmx) := contribution(k);
			hb := spech(k, k.st.basis, -1);
			if(hb < 0)
				hb = spech(k, k.st.height, -1);
			if(hb < 0)
				hb = 0;
			hb += k.mt + k.mb;
			hl = hb :: hl;
			(ha[na], wa[na]) = (hb, kmx);
			na++;
			if(kmn > mn)
				mn = kmn;
		}
		best := narrowestlines(hl, rg, b.st.flexlines);
		y := 0;
		colw := 0;
		for(i = 0; i < na; i++) {
			(hb, kmx) := (ha[i], wa[i]);
			if(y > 0 && y + rg + hb > best) {
				mx += colw + cg;
				colw = 0;
				y = 0;
			}
			if(y > 0)
				y += rg;
			y += hb;
			if(kmx > colw)
				colw = kmx;
		}
		mx += colw;
	} else if(b.kind == Kflex && b.st.flexwrap != 0 && (ph := packh(b, opcth)) >= 0) {
		# a wrapping column flex container of definite height (or a
		# max-height): the items fill columns by their flex base sizes,
		# and the columns' widths add up, with the gaps between
		# (Flexbox §9.9.1)
		rg := 0;
		if(b.st.rowgap.kind != Style->Lnormal)
			rg = res(b.st.rowgap, 0);
		cg := 0;
		if(b.st.colgap.kind != Style->Lnormal)
			cg = res(b.st.colgap, 0);
		y := 0;
		colw := 0;
		ncol := 0;
		ok := byorder(b.kids);	# in order-modified document order (col-wrap-006)
		for(i := 0; i < len ok; i++) {
			k := ok[i];
			if(isabs(k))
				continue;
			edges(k, 0);
			(kmn, kmx) := contribution(k);
			hb := spech(k, k.st.basis, ph);
			if(hb < 0)
				hb = spech(k, k.st.height, ph);
			if(hb < 0)
				hb = 0;	# its content height is not known here
			hb = clamph(k, hb, ph);	# within its min- and max-height (col-wrap-dynamic)
			hb += k.mt + k.mb;
			if(y > 0 && y + rg + hb > ph) {
				mx += colw + cg;
				colw = 0;
				y = 0;
			}
			if(y > 0)
				y += rg;
			y += hb;
			if(kmx > colw)
				colw = kmx;
			if(kmn > mn)
				mn = kmn;
			ncol++;
		}
		mx += colw;
	} else {
		fm := 0.0;	# mx unrounded: the widest child's, as its text has it (fmx)
		nrow := 0;	# a grid's items, one to a row
		gb: list of (int, int, int, int);	# a grid's items aligned by baselines in its column (colbaseshims)
		gbm := array[2] of {* => -1};
		gbr := array[2] of {* => 0};
		gbh := -1;	# a grid's height, before its items are measured (a stretched one's, as stretchbox has it)
		(fll, flr) := (0, 0);	# the floats side by side so far, left and right
		if(b.kind == Kgrid)
			gbh = definiteh(b);
		for(i := 0; i < len b.kids; i++) {
			k := b.kids[i];
			if(isabs(k))
				continue;	# out of flow: github.com's nav dropdown made each item as wide as itself
			edges(k, 0);
			kp := pcth;
			if(b.kind == Kgrid && (ra := kidrowareah(b, k, nrow, gbh)) >= 0)
				{
				pcth = ra;
				if(gridstretchy(b, k) || gridstretchgrid(b, k))
					(stretchbox, stretchbh) = (k, ra - k.mt - k.mb);
			}
			nrow++;
			(kmn, kmx) := contribution(k);
			pcth = kp;
			stretchbox = nil;
			if(b.kind == Kgrid && !b.st.dirrtl && (bs := colbaseside(ref Gi(k, 0, 1, 0, 1, 0, 0, 0, 0), b.st)) != 0 &&
			   (bo := colbaseoff(k, b.st.xposed, kmx - k.ml - k.mr)) >= 0) {
				# given what it lacks of its baseline group's, below
				if(bs == 2)
					bo = k.ml + k.orth.h + hextra(k) + k.mr - bo;
				gb = (bs, bo, kmn, kmx) :: gb;
				if(bo > gbm[bs-1])
					gbm[bs-1] = bo;
				if(k.orth != nil || b.st.xposed)
					gbr[bs-1] = 1;
				continue;
			}
			if(kmn > mn)
				mn = kmn;
			if(b.kind != Kgrid && k.st.float != 0) {
				# floats one after another are side by side: a run of
				# them on each side, until one clears it or a block
				# comes between (CSS 2.2 §10.3.5, as Blink sums them)
				if(k.st.clear == Style->Cleft || k.st.clear == Style->Cboth)
					fll = 0;
				if(k.st.clear == Style->Cright || k.st.clear == Style->Cboth)
					flr = 0;
				if(k.st.float == Style->Fleft)
					fll += kmx;
				else
					flr += kmx;
				kmx = fll + flr;
			} else
				(fll, flr) = (0, 0);
			if(kmx > mx)
				mx = kmx;
			if((f := real kmx + kidfrac(k, kmx)) > fm)
				fm = f;
		}
		for(; gb != nil; gb = tl gb) {
			(bs, bo, kmn, kmx) := hd gb;
			sh := gbm[bs-1] - bo;
			if(!gbr[bs-1])
				sh = 0;
			if(kmn + sh > mn)
				mn = kmn + sh;
			if(kmx + sh > mx) {
				mx = kmx + sh;
				fm = real mx;
			}
		}
		if(ir(fm) == mx) {
			b.fmx = fm;
			b.fgen = laygen;
		}
	}
	pcth = opcth;
	if(mx < mn)	# negative margins can make a sum smaller than its largest part
		mx = mn;
	return (mn + ex, mx + ex);
}

# The definite content height of the box whose children are being
# measured, which their percentage heights resolve against (Sizing 3
# §5.2.1); -1 when there is none.  An absolute's insets can impose one
# from outside while it is measured.
pcth := -1;
pcthbox: ref Box;
pcthval := -1;

definiteh(b: ref Box): int
{
	if(b == pcthbox)
		return pcthval;
	if(b == stretchbox && stretchbh >= 0 && b.st.height.kind == Style->Lauto)
		return max(0, stretchbh - vextra(b));	# stretched to a definite line or area (row-explicit-placement-008-ref)
	st := b.st;
	if(quirkpass(b) || b.node == 0 && b.kind == Kblock && b.parent != nil && (b.parent.kind == Kblock || b.parent.kind == Kcell))
		return pcth;	# the percentage height calculation quirk: through auto-height blocks (not a cell's child); an anonymous block is passed through, as layblock1 has it (intrinsic-size-with-anonymous-block)
	if(st.height.kind == Style->Lauto && st.aspect > 0.0 && b.kind != Kreplaced &&
	   st.width.kind == Style->Lpx && st.width.pct == 0.0) {
		# from a definite width through its aspect ratio (Sizing 4 §5.3)
		w := ir(st.width.px);
		if(!st.borderbox)
			w += hextra(b);
		h := ratioh(b, w) - vextra(b);
		if(h < 0)
			h = 0;
		return h;
	}
	if(st.height.kind == Style->Lstretch && (st.height.e != nil || pcth >= 0)) {
		# stretch(<length-percentage>): definite when its argument is;
		# stretch, when the height it fills is (intrinsic-percent-replaced-037)
		h := spech(b, st.height, pcth);
		if(h < 0)
			return -1;
		h -= vextra(b);
		if(h < 0)
			h = 0;
		return h;
	}
	if(st.height.kind != Style->Lpx)
		return -1;
	h := -1;
	if(st.height.pct == 0.0)
		h = ir(st.height.px);
	else if(pcth >= 0)
		h = ir(st.height.px + st.height.pct * real pcth / 100.0);
	else
		return -1;
	if(st.borderbox)
		h -= vextra(b);
	if(h < 0)
		h = 0;
	return h;
}

# the height a wrapping column flex container packs its columns into:
# its definite content height, else its max-height (a percentage of
# cbh, its containing block's: col-wrap-dynamic)
packh(b: ref Box, cbh: int): int
{
	if(b == stretchbox && stretchbh >= 0)
		return max(0, stretchbh - vextra(b));	# a flex item stretched to its line
	if(pcth >= 0)
		return pcth;
	if(b.st.height.kind == Style->Lauto && (b.st.minheight.kind != Style->Lauto || isscroller(b) || b.st.flexwrap != 0) && (rh := ratioh(b, b.w)) >= 0)
		return rh - vextra(b);	# from its width through its ratio (flex-aspect-ratio-007)
	if(b.st.maxheight.kind != Style->Lnone && (mh := spech(b, b.st.maxheight, cbh)) >= 0)
		return mh - vextra(b);
	return -1;
}

# is the flex item k stretched across the line (align-self: stretch or
# normal with an auto height)?
stretched(b, k: ref Box): int
{
	a := k.st.alignself;
	if(a == Style->ALauto)
		a = b.st.alignitems;
	return (a == Style->ALnormal || a == Style->ALstretch) && k.st.height.kind == Style->Lauto;
}

# a box's horizontal margins together, negative ones and all (auto
# ones are 0 here); they are part of what it contributes to a parent
# whether a padding is none at all: any, however small, keeps margins
# from collapsing through (CSS 2.2 §8.3.1), though it rounds to no
# pixels.  Wikipedia's page container has padding-top: 0.05px for that.
nopad(v: Style->Len): int
{
	return v.kind != Style->Lpx || v.px == 0.0;	# a percentage is what it resolves to (b.pt), which may be none
}

mgs(b: ref Box): int
{
	return b.ml + b.mr;
}

nz(m: int): int
{
	if(m < 0)
		return 0;
	return m;
}

inlineintrinsic(b: ref Box): (int, int)
{
	flatcw = 0;	# (a percentage is cyclic here: none)
	items := flatten(b);
	wstpass(items);
	lspass(items);
	items = hangpass(items);
	autospacepass(items);
	joinruns(items);	# measured joined, as the lines are laid out (shaping-023)
	bidiitems(b, items);	# (words' widths as drawn: revwidth; unicode-bidi-applies-to-007)
	mn := 0.0;
	mx := 0.0;
	line := 0.0;
	word := 0.0;
	# collapsible spaces count only between content: those at a line's
	# ends are removed when it is laid out
	sp := 0.0;	# collapsible space waiting for content after it
	content := 0;	# the line has content
	prevw: ref Item;	# the word before, with nothing but inline box edges since
	shy := 0;		# a soft hyphen came between: still one word for the min-content size
	trail := 0.0;	# the letter spacing after the line's last character so far: trimmed at a line's end
	edge := 0.0;	# inline box edges since the last opportunity: part of the word that follows
	afsp := 0;	# just past a breaking space: a box's closing edge here ends the line before
	held := 0.0;	# the word before that space, with the closing edges after it
	nsp := 0.0;	# collapsible unbreakable spaces at the word's end: counted once content follows
	# text-indent: the first line starts past it, and its first word
	# with it (a percentage is cyclic here: none; text-indent-intrinsic-*)
	ind := 0.0;
	if(!anonafter(b))
		ind = real res(b.st.indent, 0);
	pre := ind;	# the indent before the line's first content
	line = ind;
	if(b.st.indenteach & 2)
		(pre, line) = (0.0, 0.0);	# hanging: every line but the first (text-indent-abspos-hanging-001)
	for(l := items; l != nil; l = tl l) {
		it := hd l;
		case it.kind {
		Iword =>
			if(it.box.kind == Kmarker && !it.box.st.listinside)
				continue;	# an outside marker is beside the content, not in it (list-style-position-applies-to-005)
			w := it.w;
			if(it.hang)
				w = 0.0;	# a hanging mark takes no room
			if(it.nowrap || shy || prevw != nil && !wordgap(prevw.box, prevw.text, it, 1))
				word += w;	# no break between: one unit
			else
				word = edge + w;	# with the padding of a link it starts
			word += pre;
			pre = 0.0;
			edge = 0.0;
			shy = 0;
			hw := gluetail(l);	# hangs at the line's end
			if(hw > w)
				hw = w;
			word -= hw;	# (nor in the min-content size)
			if(it.box.st.anywhere == 2 && hw == 0.0 && !it.nowrap && len it.text > 1 && it.face != nil) {
				# overflow-wrap: anywhere breaks between any two
				# characters for the min-content size too (Text 3 §5.5;
				# overflow-wrap-min-content-size-001): its widest
				# character, the first with what came before it
				pre := word - w;
				ke := 0;
				for(k := 0; k < len it.text; k = ke) {
					ke = clusterend(it.text, k);	# (a cluster is not broken: word-break-min-content-006)
					c := it.face.width(it.text[k:ke]);
					if(k == 0)
						c += pre;
					if(ke >= len it.text) {
						word = c;
						c -= it.tls;
					}
					if(c > mn)
						mn = c;
				}
			} else if(word - it.tls > mn)
				mn = word - it.tls;
			if(hw >= w && content) {
				sp += w;
				continue;
			}
			line += sp + w - hw;
			trail = it.tls;
			sp = hw;
			content = 1;
			prevw = it;
		Ispace =>
			shy = it.text == "\u00AD";
			if(it.nowrap && !hangsep(it.text) || shy) {
				# an unbreakable space is part of the word (a hanging one
				# is never: trailing-ogham-003); so is a soft hyphen: the
				# min-content size does not hyphenate (word-break-auto-phrase-006)
				word += it.w;
				if(it.text == " " && collapsible(it.box.st))
					nsp += it.w;	# (removed at the line's end: clone-nowrap-intrinsic-size)
				else if(word > mn)
					mn = word;
			} else if(it.box.st.whitespace == Style->Wbreakspaces && !shy) {
				# break-spaces: the opportunity is after the space, so it
				# goes with what came before (white-space-intrinsic-size-001)
				word += it.w;
				if(word > mn)
					mn = word;
				word = 0.0;
				edge = 0.0;
			} else {
				held = word;
				afsp = 1;
				word = 0.0;
				edge = 0.0;
			}
			if(it.text == " " && collapsible(it.box.st) || hangsep(it.text) && hangable(it.box.st)) {
				if(content)
					sp += it.w;	# at the end it hangs
			} else {
				line += sp + it.w;
				trail = it.tls;
				sp = 0.0;
				content = 1;
			}
		Iopen or Iclose =>
			line += it.w;
			if(afsp && it.kind == Iclose) {
				# a box closing after a space ends on the line the
				# space ends: its edge is the word's before it
				# (clone-intrinsic-size, slice-intrinsic-size)
				held += it.w;
				if(held > mn)
					mn = held;
				if(it.w > 0.0)
					content = 1;
				continue;
			}
			word += it.w;
			edge += it.w;
			# a word's closing padding is part of it too; the letter
			# spacing after its last character only when padding
			# follows it (bidi-007b: each letter in a span of its own)
			wt := word - nsp;
			if(it.w == 0.0)
				wt -= trail;
			if(wt > mn)
				mn = wt;
			if(it.w > 0.0) {
				content = 1;
				trail = 0.0;
			}
			continue;	# (prevw stays: edges are no opportunity)
		Iatomic =>
			edges(it.box, 0);	# its padding and borders count; % ones are 0 here
			(kmn, kmx) := contribution(it.box);
			if(real kmn + pre > mn)
				mn = real kmn + pre;
			pre = 0.0;
			# as it advances the line (boxfrac), its margins' fractions too
			k := it.box;
			line += sp + real kmx + kidfrac(k, kmx) + mfrac(k.st.ml, k.ml, 0) + mfrac(k.st.mr, k.mr, 0);
			trail = 0.0;
			sp = 0.0;
			word = 0.0;
			edge = 0.0;
			content = 1;
		Ibreak =>
			if(line - trail > mx)
				mx = line - trail;
			line = 0.0;
			pre = 0.0;
			if((b.st.indenteach & 1) != ((b.st.indenteach & 2) >> 1)) {	# each-line, or hanging alone; not both
				line = ind;
				pre = ind;
			}
			trail = 0.0;
			word = 0.0;
			edge = 0.0;
			sp = 0.0;
			content = 0;
		Ifloat =>
			edges(it.box, 0);
			(kmn, kmx) := contribution(it.box);
			if(real kmn > mn)
				mn = real kmn;
			if(it.box.st.clear != Style->Cnone) {
				# below the floats before it: not beside them
				# (flexbox-align-self-vert-rtl-001's reference)
				if(line - trail > mx)
					mx = line - trail;
				line = 0.0;
				trail = 0.0;
			}
			line += real kmx;
		}
		if(it.kind != Iword)
			prevw = nil;
		if(it.kind != Ispace && it.kind != Iclose)
			afsp = 0;
		if(it.kind != Ispace && it.kind != Iclose && it.kind != Iopen)
			nsp = 0.0;
	}
	if(line - trail > mx)
		mx = line - trail;
	# rounded to nearest, as an inline box's edges are on the line
	# (span): a 41.4px line in a 41px box whose 41px background ends
	# where its text does, as Chromium snaps both of its 41.4 to 41.
	# The box keeps the fraction, so that its lines fit it (fitslack)
	b.fmx = mx;
	b.fgen = laygen;
	return (ir(mn), ir(mx));
}

# ---- inline formatting (CSS 2.2 §9.4.2, §10.8; CSS Text 3) ----

# How far past the line's end a word may reach and still be on it: a
# 64th of a pixel, as Chromium's LayoutUnit has it.  Half a pixel kept
# lines Chromium wraps (docs.python.org's heading, 0.36px over).  The
# other fits (preserved spaces, hanging) keep their half pixel.
FITSLACK: con 0.3;

# How far past the line's end b's lines may reach and still fit: where
# its width is its own max-content rounded (a float's, a cell's, an
# inline-block's, shrunk to fit), the fraction it was rounded down by.
# Its lines are then those of max-content: none breaks.  Not where the
# width is a length that happens to be that.
# the fraction of a pixel b's text is wider than its content width cw
# where cw is its max-content rounded (less where it was rounded up);
# else 0.  Not where cw is a width it was given that happens to be
# that: its lines break at it (a 40px box's 40.3px of text wraps)
fitfrac(b: ref Box, cw: int): real
{
	if(b.fgen != laygen || cw != ir(b.fmx))
		return 0.0;
	wv := b.st.width;
	if(wv.kind == Style->Lpx && wv.pct == 0.0) {
		g := ir(wv.px);
		if(b.st.borderbox)
			g -= hextra(b);
		if(g == cw)
			return 0.0;
	} else if(wv.kind != Style->Lauto && wv.kind != Style->Lmax && wv.kind != Style->Lmin && wv.kind != Style->Lfit)
		return 0.0;	# a percentage, calc(): taken as given
	return b.fmx - real cw;
}

nitems(la: array of ref Fline): int
{
	n := 0;
	for(i := 0; i < len la; i++)
		n += len la[i].items;
	return n;
}

# the element that starts an editing host: contenteditable, its
# parent not (Blink's HasLineIfEmpty)
editroot(b: ref Box): int
{
	d := curdoc;
	n := b.node;
	if(d == nil || n <= 0 || n >= d.n || d.nodes[n] == nil)
		return 0;
	if(!d.hasattr(n, "contenteditable") || lower(d.attr(n, "contenteditable")) == "false")
		return 0;
	p := d.nodes[n].parent;
	if(p > 0 && p < d.n && d.nodes[p] != nil && d.hasattr(p, "contenteditable") && lower(d.attr(p, "contenteditable")) != "false")
		return 0;	# (an empty value is true)
	return 1;
}

# A reversed row as wide as its items, packed at its end: from where
# they end unrounded, not its rounded width, which their rounded widths
# summed may pass by a pixel (three of 10.67, 10.67 and 11.55 in 34,
# not 32.9: flex-direction-row-vertical)
revfrac(b: ref Box, cw, nit: int): real
{
	if(b.fgen != laygen || b.fmx >= real cw || real cw - b.fmx > 0.5 * real nit + 0.01)
		return fitfrac(b, cw);
	wv := b.st.width;
	if(wv.kind != Style->Lauto && wv.kind != Style->Lmax && wv.kind != Style->Lmin && wv.kind != Style->Lfit)
		return 0.0;
	return b.fmx - real cw;
}

# where b's width is a length of its own that cw is rounded from, the
# fraction it was rounded by: a line aligned to the end or centre is
# placed in the width given (width: 7ch of a 7.83px monospace is 54.78,
# not 55: white-space-pre-wrap-trailing-spaces-001)
ownfrac(b: ref Box, cw: int): real
{
	if(b.fgen == laygen && cw == ir(b.fmx))
		return 0.0;	# fitfrac's
	wv := b.st.width;
	if(wv.kind == Style->Lauto && b.kind == Kblock && !b.inl && !isfloat(b) && !isabs(b) && (p := b.parent) != nil &&
	   p.kind == Kblock && hextra(b) == 0 && mgs(b) == 0 && p.w - hextra(p) == cw)
		return ownfrac(p, cw);	# filling its parent's width: the parent's fraction (text-align-match-parent-05)
	if(wv.kind != Style->Lpx || wv.pct != 0.0)
		return 0.0;
	u := wv.px;
	if(b.st.borderbox)
		u -= real hextra(b);
	if(ir(u) != cw)
		return 0.0;
	return u - real cw;
}

fitslack(b: ref Box, cw: int): real
{
	d := fitfrac(b, cw);
	if(d > 0.0)
		return d + 0.01;
	# a width of its own rounded down: its text has the fraction
	# (width: 4ch of a 7.83px monospace, overflow-wrap-anywhere-003)
	wv := b.st.width;
	if(wv.kind == Style->Lpx && wv.pct == 0.0) {
		u := wv.px;
		if(b.st.borderbox)
			u -= real hextra(b);
		if(ir(u) == cw && u > real cw)
			return u - real cw + 0.01;
	} else if(wv.kind == Style->Lauto && b.kind == Kblock && !b.inl && !isfloat(b) && !isabs(b) && (p := b.parent) != nil &&
	   p.kind == Kblock && hextra(b) == 0 && mgs(b) == 0 && p.w - hextra(p) == cw)
		return fitslack(p, cw);	# an anonymous block's lines are its parent's, and a block's that fills its parent's width (text-align-match-parent-05)
	return 0.0;
}

# How much wider b is than its width, unrounded: where its width is
# its own max-content rounded (fitslack's), the fraction rounded off;
# else 0.  What follows it is placed that much further, to the
# fraction (an inline-block's, a float's, a cell's neighbours)
boxfrac(b: ref Box): real
{
	return boxfracw(b, b.w);
}

# The fraction of a pixel k's max-content contribution kmx was
# rounded by, where kmx is its text's (no min-width, max-width or
# width of its own took it): what boxfrac will be at that width.
kidfrac(k: ref Box, kmx: int): real
{
	if(k.fgen != laygen || ir(k.fmx) + hextra(k) + mgs(k) != kmx)
		return 0.0;
	return boxfracw(k, kmx - mgs(k));
}

# boxfrac at border-box width w
boxfracw(b: ref Box, w: int): real
{
	if((d := fitfrac(b, w - hextra(b))) != 0.0)
		return d;
	# one box inside that fills it (a table's wrapper, rows, cell): its
	k: ref Box;
	for(i := 0; i < len b.kids; i++) {
		c := b.kids[i];
		if(isabs(c) || c.st.float != 0)
			continue;
		if(k != nil)
			return 0.0;
		k = c;
	}
	if(k == nil || k.ml + k.w + k.mr != w - hextra(b) || k.kind == Ktext)
		return 0.0;
	return boxfrac(k);
}

# The fraction of a pixel an atomic inline's border box was rounded by:
# boxfrac's, or a width of its own in pixels (width: 56.5px)
atomfrac(k: ref Box): real
{
	if((d := boxfrac(k)) != 0.0)
		return d;
	wv := k.st.width;
	if(wv.kind != Style->Lpx || wv.pct != 0.0)
		return 0.0;
	u := wv.px;
	if(k.st.borderbox)
		u -= real hextra(k);
	if(ir(u) != k.w - hextra(k))
		return 0.0;	# min-width or max-width took it
	return u - real ir(u);
}

rmax(a, b: real): real
{
	if(a > b)
		return a;
	return b;
}

Iword, Ispace, Iopen, Iclose, Iatomic, Ibreak, Ifloat, Iabs: con iota;

Item: adt {
	kind:	int;
	text:	string;
	w:	real;
	box:	ref Box;	# text run, inline box or atomic box
	face:	ref Typeface;
	nowrap:	int;		# no soft wrap here
	deco:	int;
	decocolor:	int;
	level:	int;		# bidi embedding level, set by bidiitems
	para:	int;		# the level of the paragraph it is in (plaintext: per forced break)
	tls:	real;		# text: the letter spacing after its last character (lspass)
	hang:	int;		# hanging punctuation: 1 an opening mark that starts the block, 2 a closing one that ends it (hangpass)
};

Fl: adt {
	items:	list of ref Item;	# reversed
	space:	int;		# the last thing emitted was a collapsible space
	deco:	int;
	decocolor:	int;
	wstart:	int;		# no letter since the last space: text-transform: capitalize's next letter starts a word
};

# the block container whose inline content is being flattened: a
# tab's size is its space's (Text 3 §4.2)
flatblock: ref Box;

# The inline content of b as a list of items, white space processed.
flatten(b: ref Box): list of ref Item
{
	(deco, decocolor) := flowdeco(b);
	if(b.st.fitmode == 0)	# (text-fit scales text and lines: each frag's own, text-underline-offset under text-fit)
		deco |= deco << BLOCKDECO;	# (marked the block's: drawn at the line's baseline, paintdeco1)
	f := ref Fl(nil, 1, deco, decocolor, 1);
	oflat := flatblock;
	flatblock = b;
	for(i := 0; i < len b.kids; i++)
		flat(f, b.kids[i]);
	flatblock = oflat;
	r: list of ref Item;
	for(l := f.items; l != nil; l = tl l)
		r = hd l :: r;
	return trimitems(b, r);
}

# white-space-trim (Text 4 §4.1.3): the white space a box discards
# before, after or inside it, taken out before lines are made (and
# before bidi, in source order).  Inline box edges are passed through.
trimitems(b: ref Box, items: list of ref Item): list of ref Item
{
	n := 0;
	any := b.st.wstrim & Style->WTinner;
	for(l := items; l != nil; l = tl l) {
		it := hd l;
		n++;
		if((it.kind == Iopen || it.kind == Iatomic && trimatomic(it.box)) && it.box.st.wstrim != 0)
			any = 1;
	}
	if(!any)
		return items;
	a := array[n] of ref Item;
	n = 0;
	for(l = items; l != nil; l = tl l)
		a[n++] = hd l;
	drop := array[n] of {* => 0};
	for(i := 0; i < n; i++) {
		it := a[i];
		t := it.box.st.wstrim;
		if(t == 0)
			continue;
		case it.kind {
		Iopen =>
			if(t & Style->WTbefore)
				trimrun(a, drop, i - 1, -1, 0, nil);
			if(t & Style->WTinner)
				trimrun(a, drop, i + 1, 1, 1, it.box);
		Iclose =>
			if(t & Style->WTafter)
				trimrun(a, drop, i + 1, 1, 0, nil);
			if(t & Style->WTinner)
				trimrun(a, drop, i - 1, -1, 1, it.box);
		Iatomic =>
			if(trimatomic(it.box)) {
				if(t & Style->WTbefore)
					trimrun(a, drop, i - 1, -1, 0, nil);
				if(t & Style->WTafter)
					trimrun(a, drop, i + 1, 1, 0, nil);
			}
		}
	}
	if(b.st.wstrim & Style->WTinner) {
		# a block container's: its white space to the last segment
		# break before its content, and from the first after it
		first := 0;
		while(first < n && (wsitem(a[first], 1) || edgeitem(a[first])))
			first++;
		for(j := first - 1; j >= 0; j--)
			if(a[j].kind == Ibreak) {
				for(k := 0; k <= j; k++)
					if(wsitem(a[k], 1))
						drop[k] = 1;
				break;
			}
		last := n - 1;
		while(last >= 0 && (wsitem(a[last], 1) || edgeitem(a[last])))
			last--;
		for(j = last + 1; j < n; j++)
			if(a[j].kind == Ibreak) {
				for(k := j; k < n; k++)
					if(wsitem(a[k], 1))
						drop[k] = 1;
				break;
			}
	}
	r: list of ref Item;
	for(i = n - 1; i >= 0; i--)
		if(!drop[i])
			r = a[i] :: r;
	return r;
}

# from a[i] on in direction d, the white space a trim takes: collapsible
# spaces, or (all) any white space, preserved spaces and newlines too,
# within the box in (discard-inner's own edges stop it)
trimrun(a: array of ref Item, drop: array of int, i, d, all: int, in: ref Box)
{
	for(; i >= 0 && i < len a; i += d) {
		it := a[i];
		if(edgeitem(it)) {
			if(in != nil && it.box == in)
				return;
			continue;
		}
		if(!wsitem(it, all))
			return;
		drop[i] = 1;
	}
}

edgeitem(it: ref Item): int
{
	return it.kind == Iopen || it.kind == Iclose || it.kind == Ifloat || it.kind == Iabs;
}

# white space: a collapsible space, or (all) a preserved one, a tab or
# a preserved newline; the collapsibility is its own text's
wsitem(it: ref Item, all: int): int
{
	if(it.kind == Ibreak)
		return all && it.box != nil && it.box.kind == Ktext;
	if(it.kind != Ispace)
		return 0;
	if(all)
		return 1;
	case it.box.st.whitespace {
	Style->Wnormal or Style->Wnowrap or Style->Wpreline =>
		return it.text != "\t";
	}
	return 0;
}

# an atomic inline white-space-trim applies to: a block container
# (an inline-block), not a replaced box, a flex or grid container
trimatomic(b: ref Box): int
{
	return b.kind == Kblock && b.node != 0;
}

# The text decorations of the block container b's inline content: its
# own and those propagated to it from its ancestors, down through
# in-flow boxes (blocks, table parts, anonymous boxes) but not into
# floats, absolutes or atomic inlines (CSS 2.2 §16.3.1); the colour is
# the nearest decorated box's.
flowdeco(b: ref Box): (int, int)
{
	d := 0;
	c := 0;
	for(k := b; k != nil; k = k.parent) {
		if(k.st.decoration != 0) {
			if(d == 0)
				c = k.st.decorationcolor;
			d |= k.st.decoration;
		}
		if(k.inl || isoof(k) || quirktable(k))
			break;
	}
	return (d, c);
}

emit(f: ref Fl, it: ref Item)
{
	f.items = it :: f.items;
}

# the width an inline box's percentage margins and padding resolve
# against: its containing block's, as it is laid out (text-indent-percentage-001)
flatcw := 0;

flat(f: ref Fl, b: ref Box)
{
	case b.kind {
	Ktext =>
		text(f, b);
	Kmarker =>
		markeritem(f, b);
	Kbr =>
		emit(f, ref Item(Ibreak, nil, 0.0, b, nil, 0, 0, 0, 0, 0, 0.0, 0));
		f.space = 1;
	Kinline =>
		edges(b, flatcw);
		odeco := f.deco;
		ocol := f.decocolor;
		if(quirktable(b))
			f.deco = 0;
		if(b.st.decoration != 0) {
			f.deco |= b.st.decoration;
			f.decocolor = b.st.decorationcolor;
		}
		# its start edge, then its end: a right-to-left box starts at its
		# right (rtl-basic)
		(sw, ew) := (b.ml + b.bl + b.pl, b.mr + b.br + b.pr);
		if(b.st.dirrtl)
			(sw, ew) = (ew, sw);
		emit(f, ref Item(Iopen, nil, real sw, b, nil, 0, 0, 0, 0, 0, 0.0, 0));
		inner := b.st.wstrim & Style->WTinner;	# its edges' white space is its own to discard (trimitems): none collapses across them
		if(inner)
			f.space = 0;
		for(i := 0; i < len b.kids; i++)
			flat(f, b.kids[i]);
		emit(f, ref Item(Iclose, nil, real ew, b, nil, 0, 0, 0, 0, 0, 0.0, 0));
		if(inner)
			f.space = 0;
		f.deco = odeco;
		f.decocolor = ocol;
	* =>
		if(isabs(b))
			emit(f, ref Item(Iabs, nil, 0.0, b, nil, 0, 0, 0, 0, 0, 0.0, 0));
		else if(isfloat(b))
			emit(f, ref Item(Ifloat, nil, 0.0, b, nil, 0, 0, 0, 0, 0, 0.0, 0));
		else {
			emit(f, ref Item(Iatomic, nil, 0.0, b, nil, 0, 0, 0, 0, 0, 0.0, 0));
			f.space = 0;
		}
	}
}

# A list marker is one unbreakable piece; outside the content it takes
# no room on the line.
markeritem(f: ref Fl, b: ref Box)
{
	if(b.img != nil) {
		# an image marker: a word of its width, painted as the image
		emit(f, ref Item(Iword, "", real b.iw, b, face(b.st), 1, 0, 0, 0, 0, 0.0, 0));
		f.space = 1;
		return;
	}
	if(b.text == "")
		return;
	fc := face(b.st);
	# an inside marker is its own bidi isolate (::marker in html.css)
	iso := b.st.listinside && isolating(b.st.unicodebidi);
	if(iso)
		emit(f, ref Item(Iopen, nil, 0.0, b, nil, 0, 0, 0, 0, 0, 0.0, 0));
	emit(f, ref Item(Iword, b.text, fc.width(b.text), b, fc, 1, 0, 0, 0, 0, 0.0, 0));
	if(iso)
		emit(f, ref Item(Iclose, nil, 0.0, b, nil, 0, 0, 0, 0, 0, 0.0, 0));
	f.space = 1;
}

isspace(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r';	# (a form feed is a control character, drawn: control-chars-00C)
}

# CJK and the like break between any two characters
# s without its soft hyphens (U+00AD)
noshy(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == 16rAD)
			break;
	if(i == len s)
		return s;
	r := "";
	for(i = 0; i < len s; i++)
		if(s[i] != 16rAD)
			r[len r] = s[i];
	return r;
}

# Whether a line may break between a and b with no space between them
# (UAX #14, the part that matters inside a run of letters): on either
# side of an ideograph or a Hangul syllable, except before closing
# punctuation, non-starters, marks and the like (LB13, LB21, LB22,
# LB24), after opening punctuation (LB14), around quotation marks
# (LB19), across glue and joiners (LB11, LB12) and inside a Hangul
# syllable's jamo (LB26).  Letters without spaces do not break.
lbmode := 0;	# line-break of the text being broken: 0 normal, 1 loose, 2 strict (Text 4 §5.3)
lbcjk := 0;	# its language is Chinese or Japanese
lbbreakall := 0;	# word-break: break-all: letters break like ideographs, punctuation keeps its rules
lbkeepall := 0;	# word-break: keep-all: no break between the letters of Chinese, Japanese and Korean

# the viramas that join consonants into conjuncts (InCB=Linker)
indiclinker(c: int): int
{
	return c == 16r94D || c == 16r9CD || c == 16rACD || c == 16rB4D || c == 16rC4D || c == 16rD4D;
}

# the consonants of those scripts (InCB=Consonant)
incbconsonant(c: int): int
{
	return c >= 16r915 && c <= 16r939 || c >= 16r958 && c <= 16r95F || c >= 16r978 && c <= 16r97F ||
		c >= 16r995 && c <= 16r9A8 || c >= 16r9AA && c <= 16r9B0 || c == 16r9B2 || c >= 16r9B6 && c <= 16r9B9 || c >= 16r9DC && c <= 16r9DF || c == 16r9F0 || c == 16r9F1 ||
		c >= 16rA95 && c <= 16rAA8 || c >= 16rAAA && c <= 16rAB0 || c == 16rAB2 || c == 16rAB3 || c >= 16rAB5 && c <= 16rAB9 || c == 16rAF9 ||
		c >= 16rB15 && c <= 16rB28 || c >= 16rB2A && c <= 16rB30 || c == 16rB32 || c == 16rB33 || c >= 16rB35 && c <= 16rB39 || c >= 16rB5C && c <= 16rB5F || c == 16rB71 ||
		c >= 16rC15 && c <= 16rC28 || c >= 16rC2A && c <= 16rC39 || c >= 16rC58 && c <= 16rC5A ||
		c >= 16rD15 && c <= 16rD3A;
}

lbbreak(a, b: int): int
{
	# two ASCII letters or digits (AL, NU): no break, unless break-all;
	# most of a page's text, each pair two calls of lbclass otherwise
	if(!lbbreakall && asciialnum(a) && asciialnum(b))
		return 0;
	if(bidi == nil)
		return isideo(a) || isideo(b);
	ca := bidi->lbclass(a);
	cb := bidi->lbclass(b);
	if(lbkeepall) {
		# keep-all: the letters of Chinese, Japanese and Korean break as
		# other letters do, not beside each other, Latin letters, digits
		# or brackets (Text 4 §5.2; word-break-keep-all-005: the
		# ideographic space is not a letter; -011), but after a comma or
		# full stop (-001)
		if(cjkletter(ca) && cjkletter(cb))
			return 0;
		if(cjkletter(ca))
			ca = Bidi->LBAL;
		if(cjkletter(cb))
			cb = Bidi->LBAL;
		if(ca == Bidi->LBCL && cjkstop(a) && !lbnever(cb))
			return 1;
	}
	if(lbbreakall) {
		if(indiclinker(a) && incbconsonant(b))
			return 0;	# a conjunct is one grapheme cluster (UAX #29 GB9c; word-break-break-all-008)
		if(ca == Bidi->LBAL || ca == Bidi->LBNU || ca == Bidi->LBCM && cb != Bidi->LBCM && cb != Bidi->LBZWJ)
			ca = Bidi->LBID;	# (a mark goes with its letter, LB9, and breaks after as it would: word-break-break-all-007)
		if(cb == Bidi->LBAL || cb == Bidi->LBNU)
			cb = Bidi->LBID;
	}
	if(lbmode == 2 && cb == Bidi->LBCJ)
		cb = Bidi->LBNS;	# strict: no break before small kana and the prolonged sound mark
	# line-break: loose in Chinese and Japanese (Text 4 §5.3) also
	# breaks before non-starters (iteration marks, centred punctuation,
	# small kana), before postfixes and after prefixes
	loosecjk := lbmode == 1 && lbcjk;
	case cb {
	Bidi->LBNS =>
		if(lbmode != 2 && lbcjk && (b == 16r301C || b == 16r30A0))
			break;	# normal and loose, in Chinese and Japanese: before 〜 and ゠
		if(loosecjk)
			break;
		return 0;
	Bidi->LBBA =>
		if(lbmode == 1 && (b == 16r2010 || b == 16r2013))
			break;	# loose: before a hyphen and an en dash
		return 0;
	Bidi->LBEX or Bidi->LBPO =>
		if(loosecjk)
			break;
		return 0;
	Bidi->LBIN =>
		if(loosecjk && (ca == Bidi->LBIN || ca == Bidi->LBID))
			return 1;	# loose: between inseparable characters, ‥ and … (Text 3 §5.2; line-break-loose-015)
		return 0;
	Bidi->LBQU =>
		# an opening quotation mark after an East Asian letter (UAX
		# #14 15.1, LB19 and LB19a: quotes hold only where what is
		# beside them is not East Asian)
		if(!(eawide(a) && quoteinitial(b)))
			return 0;
	Bidi->LBCL or Bidi->LBCP or Bidi->LBIS or Bidi->LBSY or
	Bidi->LBHY or Bidi->LBCM or Bidi->LBZWJ or Bidi->LBWJ or Bidi->LBGL =>
		return 0;
	}
	case ca {
	Bidi->LBPR =>
		if(!loosecjk)
			return 0;
	Bidi->LBQU =>
		# a closing one before an East Asian letter (line-break-quotation-double-cjk-001)
		if(!(eawide(b) && quotefinal(a)))
			return 0;
	Bidi->LBOP or Bidi->LBBB or Bidi->LBZWJ or Bidi->LBWJ or Bidi->LBGL or Bidi->LBCM =>
		return 0;
	Bidi->LBBA =>
		return 1;	# break after (LB31), a soft hyphen's included (text() keeps it as an item)
	Bidi->LBJL =>
		if(cb == Bidi->LBJL || cb == Bidi->LBJV || cb == Bidi->LBH2 || cb == Bidi->LBH3)
			return 0;
	Bidi->LBJV or Bidi->LBH2 =>
		if(cb == Bidi->LBJV || cb == Bidi->LBJT)
			return 0;
	Bidi->LBJT or Bidi->LBH3 =>
		if(cb == Bidi->LBJT)
			return 0;
	Bidi->LBEB =>
		if(cb == Bidi->LBEM)
			return 0;	# an emoji and its skin tone (LB30b; line-breaking-013)
	}
	# an em dash (B2, which lbclass takes for AL): a break before it and
	# after it (LB31), none between two (LB17); "anyone—human" was one
	# word, and Bootstrap's lead took a line more than Chromium's
	if(isb2(a) || isb2(b))
		return !(isb2(a) && isb2(b));
	return lbideo(ca) || lbideo(cb);
}

# East Asian Wide and Fullwidth (UAX #11), as UAX #14's $EastAsian
# has them, near enough
eawide(c: int): int
{
	return c >= 16r1100 && c <= 16r115F || c >= 16r2E80 && c <= 16rA4CF && c != 16r303F ||
		c >= 16rAC00 && c <= 16rD7A3 || c >= 16rF900 && c <= 16rFAFF || c >= 16rFE30 && c <= 16rFE4F ||
		c >= 16rFF00 && c <= 16rFF60 || c >= 16rFFE0 && c <= 16rFFE6 || c >= 16r20000 && c <= 16r3FFFD;
}

# quotation marks of general category Pi and Pf
quoteinitial(c: int): int
{
	return c == 16rAB || c == 16r2018 || c == 16r201B || c == 16r201C || c == 16r201F || c == 16r2039 || c == 16r2E02 || c == 16r2E04 || c == 16r2E09 || c == 16r2E0C || c == 16r2E1C || c == 16r2E20;
}

quotefinal(c: int): int
{
	return c == 16rBB || c == 16r2019 || c == 16r201D || c == 16r203A || c == 16r2E03 || c == 16r2E05 || c == 16r2E0A || c == 16r2E0D || c == 16r2E1D || c == 16r2E21;
}

isb2(c: int): int
{
	return c == 16r2014 || c == 16r2E3A || c == 16r2E3B;
}

# an SVG viewBox attribute's four numbers, or nil
viewbox(s: string): array of real
{
	if(s == nil)
		return nil;
	a := array[4] of real;
	k := 0;
	i := 0;
	while(k < 4) {
		while(i < len s && (s[i] == ' ' || s[i] == ',' || s[i] == '\t' || s[i] == '\n'))
			i++;
		if(i >= len s)
			return nil;
		st := i;
		while(i < len s && (s[i] >= '0' && s[i] <= '9' || s[i] == '.' || s[i] == '-' || s[i] == '+' || s[i] == 'e' || s[i] == 'E'))
			i++;
		if(i == st)
			return nil;
		a[k++] = real s[st:i];
	}
	return a;
}

# the character the break rules see before s[i]: a combining mark
# takes its base's class (LB9), so look back past them (not a joiner:
# nothing breaks after one, LB8a)
lbbase(s: string, i, st0: int): int
{
	if(bidi == nil || s[i] >= ' ' && s[i] < 16r7F)
		return i;	# (printable ASCII: no combining mark, no control, class CM)
	while(i > st0 && bidi->lbclass(s[i]) == Bidi->LBCM)
		i--;
	return i;
}

asciialnum(c: int): int
{
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9';
}

# the classes a line breaks beside: ideographs, emoji, Hangul (CJ as
# in line-break: normal)
lbideo(cl: int): int
{
	case cl {
	Bidi->LBID or Bidi->LBCJ or Bidi->LBEB or Bidi->LBEM or Bidi->LBH2 or Bidi->LBH3 or
	Bidi->LBJL or Bidi->LBJV or Bidi->LBJT =>
		return 1;
	}
	return 0;
}

isideo(c: int): int
{
	return (c >= 16r2E80 && c <= 16r9FFF) || (c >= 16rAC00 && c <= 16rD7AF) ||
		(c >= 16rF900 && c <= 16rFAFF) || (c >= 16rFF00 && c <= 16rFFEF) || c >= 16r20000;
}

# text-transform (Text 3 §2.1): Unicode case mapping, with the content
# language's tailoring; capitalize takes the first letter of each word
# (after white space or punctuation) to title case; full-width maps
# ASCII to the full-width forms
transform(s: string, t: int, first: int, lang: string): string
{
	s = casemap(s, t & Style->TTcase, first, lang);
	if(t & Style->TTfull) {
		# spaces are mapped by text() once collapsed
		for(i := 0; i < len s; i++)
			if(s[i] >= '!' && s[i] <= '~')
				s[i] += 16rFF01 - '!';
	}
	if(t & Style->TTkana)
		for(i := 0; i < len s; i++)
			s[i] = fullkana(s[i]);
	if(t & Style->TTmath && len s == 1)
		s[0] = mathitalic(s[0]);
	return s;
}

# math-auto (Text 4, MathML Core's italic mathvariant): a text of one
# letter is its mathematical italic
mathitalic(c: int): int
{
	if(c == 'h')
		return 16r210E;	# Planck's constant, which the italic block leaves out
	if(c >= 'A' && c <= 'Z')
		return 16r1D434 + c - 'A';
	if(c >= 'a' && c <= 'z')
		return 16r1D44E + c - 'a';
	if(c >= 16r391 && c <= 16r3A1)
		return 16r1D6E2 + c - 16r391;
	if(c >= 16r3A3 && c <= 16r3A9)
		return 16r1D6F4 + c - 16r3A3;
	if(c >= 16r3B1 && c <= 16r3C9)
		return 16r1D6FC + c - 16r3B1;
	case c {
	16r131 =>	return 16r1D6A4;	# dotless i, j
	16r237 =>	return 16r1D6A5;
	16r3F4 =>	return 16r1D6F3;	# capital theta symbol
	16r2207 =>	return 16r1D6FB;	# nabla
	16r2202 =>	return 16r1D715;	# partial differential
	16r3F5 =>	return 16r1D716;	# lunate epsilon
	16r3D1 =>	return 16r1D717;	# theta symbol
	16r3F0 =>	return 16r1D718;	# kappa symbol
	16r3D5 =>	return 16r1D719;	# phi symbol
	16r3F1 =>	return 16r1D71A;	# rho symbol
	16r3D6 =>	return 16r1D71B;	# pi symbol
	}
	return c;
}

# full-size-kana (Text 3 §2.1, its table): small kana to their full size
smallkana := array[] of {
	16r3041, 16r3042, 16r3043, 16r3044, 16r3045, 16r3046, 16r3047, 16r3048, 16r3049, 16r304A,
	16r3063, 16r3064, 16r3083, 16r3084, 16r3085, 16r3086, 16r3087, 16r3088, 16r308E, 16r308F,
	16r3095, 16r304B, 16r3096, 16r3051,
	16r30A1, 16r30A2, 16r30A3, 16r30A4, 16r30A5, 16r30A6, 16r30A7, 16r30A8, 16r30A9, 16r30AA,
	16r30C3, 16r30C4, 16r30E3, 16r30E4, 16r30E5, 16r30E6, 16r30E7, 16r30E8, 16r30EE, 16r30EF,
	16r30F5, 16r30AB, 16r30F6, 16r30B1,
	16r31F0, 16r30AF, 16r31F1, 16r30B7, 16r31F2, 16r30B9, 16r31F3, 16r30C8, 16r31F4, 16r30CC,
	16r31F5, 16r30CF, 16r31F6, 16r30D2, 16r31F7, 16r30D5, 16r31F8, 16r30D8, 16r31F9, 16r30DB,
	16r31FA, 16r30E0, 16r31FB, 16r30E9, 16r31FC, 16r30EA, 16r31FD, 16r30EB, 16r31FE, 16r30EC,
	16r31FF, 16r30ED,
	16rFF67, 16rFF71, 16rFF68, 16rFF72, 16rFF69, 16rFF73, 16rFF6A, 16rFF74, 16rFF6B, 16rFF75,
	16rFF6C, 16rFF94, 16rFF6D, 16rFF95, 16rFF6E, 16rFF96, 16rFF6F, 16rFF82,
	16r1B132, 16r3053, 16r1B150, 16r3090, 16r1B151, 16r3091, 16r1B152, 16r3092,
	16r1B155, 16r30B3, 16r1B164, 16r30F0, 16r1B165, 16r30F1, 16r1B166, 16r30F2, 16r1B167, 16r30F3,
};

fullkana(c: int): int
{
	if(c < 16r3041)
		return c;
	for(i := 0; i < len smallkana; i += 2)
		if(smallkana[i] == c)
			return smallkana[i+1];
	return c;
}

casemap(s: string, t: int, first: int, lang: string): string
{
	case t {
	Style->TTupper =>
		if(bidi != nil)
			return bidi->toupper(s, lang);
		for(i := 0; i < len s; i++)
			if(s[i] >= 'a' && s[i] <= 'z')
				s[i] -= 32;
	Style->TTlower =>
		if(bidi != nil)
			return bidi->tolower(s, lang);
		for(i := 0; i < len s; i++)
			if(s[i] >= 'A' && s[i] <= 'Z')
				s[i] += 32;
	Style->TTcap =>
		at := first;
		r := "";
		for(i := 0; i < len s; i++) {
			c := s[i];
			if(at && (c == 'i' || c == 'I') && i+1 < len s && (s[i+1] == 'j' || s[i+1] == 'J') &&
			   len lang >= 2 && lang[0:2] == "nl" && (len lang == 2 || lang[2] == '-')) {
				r += "IJ";	# Dutch's digraph, both letters (text-transform-tailoring-001)
				i++;
			} else if(at && bidi != nil && !isspace(c) && !bidi->punct(c))
				r += bidi->totitle(c, lang);
			else if(at && c >= 'a' && c <= 'z')
				r[len r] = c - 32;
			else
				r[len r] = c;
			at = isspace(c) || c == 16ra0 || bidi != nil && bidi->punct(c) && c != 16rb7 && c != 16r387 && c != 16r2027 || c == '-';	# (a middle dot is inside a word, UAX 29's MidLetter: cancel·lar, text-transform-capitalize-035)	# (a no-break space separates words too: c545-txttrans-000)
		}
		return r;
	}
	return s;
}

# the content language of node n: the nearest lang attribute, lower-cased
# n's language, by its lang (or xml:lang) or its nearest ancestor's;
# each node's kept for the layout (asked for each text run, several
# times: Wikipedia's 10,000 nodes, a walk up the tree each)
langs: array of string;
langgen := 0;	# the layout langs is for
langdoc: ref Doc;

langof(n: int): string
{
	if(curdoc == nil)
		return nil;
	if(langgen != laygen || langdoc != curdoc || len langs < curdoc.n) {
		langs = array[curdoc.n] of string;
		langgen = laygen;
		langdoc = curdoc;
	}
	return langof1(n);
}

Nolang: con " ";	# known to have none

langof1(n: int): string
{
	if(n <= 0 || n >= len langs)
		return nil;
	if((l := langs[n]) != nil) {
		if(l == Nolang)
			return nil;
		return l;
	}
	l = curdoc.attr(n, "lang");
	if(l == nil)
		l = curdoc.attr(n, "xml:lang");
	if(l != nil)
		l = lower(l);
	else if((p := curdoc.nodes[n].parent) != 0)
		l = langof1(p);
	if(l == nil)
		langs[n] = Nolang;
	else
		langs[n] = l;
	return l;
}

# East Asian Width F, W or H (not A), and not Hangul: the characters a
# segment break between is removed (Text 3 §4.1.2)
eaw(c: int): int
{
	if(c >= 16r1100 && c <= 16r115F || c >= 16r3130 && c <= 16r318F || c >= 16rAC00 && c <= 16rD7AF)
		return 0;	# Hangul
	return c >= 16r2E80 && c <= 16r303E || c >= 16r3041 && c <= 16r33FF || c >= 16r3400 && c <= 16r4DBF ||
		c >= 16r4E00 && c <= 16r9FFF || c >= 16rA000 && c <= 16rA4CF || c >= 16rF900 && c <= 16rFAFF ||
		c >= 16rFE30 && c <= 16rFE4F || c >= 16rFF00 && c <= 16rFF60 || c >= 16rFF61 && c <= 16rFF9F ||
		c >= 16rFFE0 && c <= 16rFFEE || c >= 16r1F300 && c <= 16r1F64F || c >= 16r1F900 && c <= 16r1F9FF ||
		c >= 16r20000 && c <= 16r3FFFD;
}

# Collapsible segment breaks that are removed go now, with the white
# space collapsed about them, so that the text either side is one run
# to the word splitter (it rounds per word: segment-break-
# transformation-punctuation-001).  The rest become spaces later.
segbreaks(s: string, keepnl, cj: int, b: ref Box): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n' && !keepnl)
			break;
	if(i == len s)
		return s;
	r := "";
	i = 0;
	while(i < len s) {
		c := s[i];
		if(!isspace(c) || c == '\n' && keepnl) {
			r[len r] = c;
			i++;
			continue;
		}
		i0 := i;
		nl := 0;
		while(i < len s && isspace(s[i]) && !(s[i] == '\n' && keepnl)) {
			if(s[i] == '\n')
				nl = 1;
			i++;
		}
		if(nl && i0 > 0 && i < len s) {
			# removed or a space by the characters about it, default-
			# ignorable ones aside (Text 4 §4.3.3, the rules the UA's)
			p := i0 - 1;
			while(p > 0 && ignorable(s[p]))
				p--;
			q := i;
			while(q < len s - 1 && ignorable(s[q]))
				q++;
			if(removable(s[p], s[q], cj))
				continue;
		} else if(nl && b != nil && (i0 == 0 && i < len s && edgechar(b, -1) == 16r200B || i == len s && i0 > 0 && edgechar(b, 1) == 16r200B)) {
			# at the text's edge, beside a zero width space in the
			# text before or after it, through inline boxes and past
			# out-of-flow ones (segment-break-transformation-018, -019)
			continue;
		}
		r += s[i0:i];
	}
	return r;
}

# the character nearest b in the text before it (dir -1) or after it
# (1), through inline boxes and past out-of-flow ones, or -1
edgechar(b: ref Box, dir: int): int
{
	(t, f) := besidetext(b, dir);
	if(f <= 0 || len t == 0)
		return -1;
	if(dir < 0)
		return t[len t - 1];
	return t[0];
}

# Is the segment break between a and b removed?  Beside a zero width
# space; between East Asian wide characters; and in Chinese or Japanese
# text beside East Asian punctuation, a symbol or the ideographic space
# (segment-break-transformation-removable-1, -punctuation-001..003)
removable(a, b, cj: int): int
{
	if(a == 16r200B || b == 16r200B)
		return 1;
	if(eaw(a) && eaw(b))
		return 1;
	if(!cj)
		return 0;
	if(cjkpunct(a) || cjkpunct(b))
		return 1;
	# punctuation or a symbol of ambiguous width beside a wide letter
	# (Text 4 §4.1.3; writing-system-segment-break-001: “ and ” by
	# katakana)
	return ambpunct(a) && eaw(b) && b < 16r1F300 || ambpunct(b) && eaw(a) && a < 16r1F300;
}

# punctuation and symbols of East Asian Width A
ambpunct(c: int): int
{
	case c {
	16rA1 or 16rA4 or 16rA7 or 16rA8 or 16rB0 or 16rB1 or 16rB4 or 16rB6 or 16rB7 or 16rBF or 16rD7 or 16rF7 or
	16r2010 or 16r2013 or 16r2014 or 16r2015 or 16r2016 or 16r2018 or 16r2019 or 16r201C or 16r201D or
	16r2020 or 16r2021 or 16r2022 or 16r2024 or 16r2025 or 16r2026 or 16r2027 or 16r2030 or 16r2032 or 16r2033 or
	16r2035 or 16r203B or 16r203E or 16r2103 or 16r2109 or 16r2113 or 16r2116 or 16r2121 or 16r2122 or 16r2126 or
	16r212B or 16r2605 or 16r2606 or 16r2609 or 16r260E or 16r260F or 16r261C or 16r261E or 16r2640 or 16r2642 or
	16r2660 or 16r2661 or 16r2663 or 16r2664 or 16r2665 or 16r2667 or 16r2668 or 16r2669 or 16r266A or 16r266C or
	16r266D or 16r266F =>
		return 1;
	}
	return c >= 16r2190 && c <= 16r2199 || c >= 16r21D2 && c <= 16r21D4 || c >= 16r2200 && c <= 16r22FF && c != 16r2201 ||
		c >= 16r2460 && c <= 16r24FF || c >= 16r2500 && c <= 16r254B || c >= 16r25A0 && c <= 16r25FF;
}

# East Asian punctuation and symbols of width F, W or H
cjkpunct(c: int): int
{
	if(c >= 16r3005 && c <= 16r3007)
		return 0;	# 々 〆 〇: letters
	return c >= 16r3000 && c <= 16r303F || c == 16r30FB || c >= 16rFE30 && c <= 16rFE6B ||
		c >= 16rFF01 && c <= 16rFF0F || c >= 16rFF1A && c <= 16rFF20 || c >= 16rFF3B && c <= 16rFF40 ||
		c >= 16rFF5B && c <= 16rFF65 || c >= 16rFFE0 && c <= 16rFFEE;
}

# default-ignorable: variation selectors, joiners, marks of direction,
# the bidi controls, the soft hyphen (segment-break-transformation-ignorable-1)
ignorable(c: int): int
{
	return c == 16rAD || c == 16r34F || c == 16r61C || c == 16r180E || c >= 16r200C && c <= 16r200F || c >= 16r202A && c <= 16r202E ||
		c >= 16r2060 && c <= 16r206F || c >= 16rFE00 && c <= 16rFE0F || c == 16rFEFF;
}

# whether a word is nothing but bidi controls: invisible, and no
# character to white space collapsing (Text 3 §4.1.1)
bidictls(s: string): int
{
	if(s == nil)
		return 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(!(c >= 16r202A && c <= 16r202E || c >= 16r2066 && c <= 16r2069 || c >= 16r200E && c <= 16r200F || c == 16r61C))
			return 0;
	}
	return 1;
}

crtospace(s: string): string
{
	r := s;
	for(i := 0; i < len r; i++)
		if(r[i] == '\r')
			r[i] = ' ';
	return r;
}

text(f: ref Fl, b: ref Box)
{
	st := b.st;
	if(st.fontsize <= 0.0 || st.fsadjkind >= 0 && st.fsadj == 0.0) {
		# font-size: 0 (or font-size-adjust: 0, font-size-adjust-zero-1) shows nothing, but a preserved newline still ends
		# the line, and a preserved tab is as wide as a tab-size length
		ws0 := st.whitespace;
		fc0 := face(st);
		for(k0 := 0; k0 < len b.text; k0++) {
			c0 := b.text[k0];
			if(c0 == '\n' && ws0 != Style->Wnormal && ws0 != Style->Wnowrap) {
				emit(f, ref Item(Ibreak, nil, 0.0, b, fc0, 0, 0, 0, 0, 0, 0.0, 0));
				f.space = 1;
			} else if(c0 == '\t' && ws0 != Style->Wnormal && ws0 != Style->Wnowrap && ws0 != Style->Wpreline && st.tabsize < 0.0) {
				emit(f, ref Item(Ispace, "\t", -st.tabsize, b, fc0, ws0 == Style->Wpre, f.deco, f.decocolor, 0, 0, 0.0, 0));
				f.space = 0;
			}
		}
		# and its words, though they show nothing, are content: a line
		# box with a baseline (inline-block-baseline-016); and the
		# first of them with a direction keeps it, as a mark, for the
		# bidi algorithm (a Hebrew letter of no size still makes its
		# run right to left)
		for(k1 := 0; k1 < len b.text; k1++)
			if(!isspace(b.text[k1])) {
				mk := "";
				for(k2 := k1; k2 < len b.text; k2++)
					case bidi->class(b.text[k2]) {
					Bidi->L =>
						mk = "\u200E";
						k2 = len b.text;
					Bidi->R or Bidi->AL =>
						mk = "\u200F";
						k2 = len b.text;
					}
				emit(f, ref Item(Iword, mk, 0.0, b, fc0, 1, f.deco, f.decocolor, 0, 0, 0.0, 0));
				f.space = 0;
				break;
			}
		return;
	}
	fc := face(st);
	lang := langof(b.node);
	# its words, spaces and breaks: the same each layout for the same
	# text in the same style, so kept, by node (but not when text-
	# transform makes them depend on what came before)
	segs: list of ref Seg;
	ok := 0;
	cache := st.transform == Style->TTnone && b.node > 0;
	if(cache)
		(ok, segs) = cachedsegs(b, st, fc, lang);
	if(!ok) {
		segs = textsegs(b, st, fc, lang, f.space || f.wstart);
		if(cache)
			keepsegs(b, st, fc, lang, segs);
	}
	for(; segs != nil; segs = tl segs) {
		g := hd segs;
		if(g.collapse) {
			# a run of collapsible white space
			if(f.space && !g.it.nowrap) {
				# collapsed into a space before it: a break opportunity is
				# decided on the text before collapsing (Text 3 §4.1.1), so
				# that space may break if this one could
				for(pl := f.items; pl != nil; pl = tl pl) {
					if((hd pl).kind == Iopen || (hd pl).kind == Iclose)
						continue;
					if((hd pl).kind == Ispace)
						(hd pl).nowrap = 0;
					break;
				}
			}
			if(!f.space) {
				emit(f, segitem(g, b, fc, f));
				f.space = 1;
			}
			continue;
		}
		emit(f, segitem(g, b, fc, f));
		if(!bidictls(g.it.text))	# (bidi controls alone: the space after them still collapses, white-space-collapsing-bidi-001)
			f.space = g.space;
	}
	# a word's punctuation before its first letter, in a box before
	# the letter's: the letter still starts the word (text-transform-cap-003)
	for(k := len b.text - 1; k >= 0; k--) {
		c := b.text[k];
		if(isspace(c)) {
			f.wstart = 1;
			break;
		}
		if(bidi == nil || !bidi->punct(c)) {
			f.wstart = 0;
			break;
		}
	}
}

# What text() makes of a text run before what came before it is known:
# an item, or (collapse) a run of collapsible white space, the space it
# leaves if not collapsed into one before it.  The items are patterns,
# without the box, face and decoration they are emitted with.
Seg: adt {
	it:	ref Item;
	collapse:	int;
	space:	int;	# what Fl.space is after it
	deco:	int;	# it takes the flow's decoration
};

segitem(g: ref Seg, b: ref Box, fc: ref Typeface, f: ref Fl): ref Item
{
	it := ref *g.it;
	it.box = b;
	it.face = fc;
	if(g.deco)
		(it.deco, it.decocolor) = (f.deco, f.decocolor);
	return it;
}

# the segments of b's text; space0, whether what came before ended with
# a collapsible space, matters only to text-transform
# hyphens: auto for the text of b, s: a word that goes on into the
# text before or after it, through inline boxes and past out-of-flow
# ones, is hyphenated whole, and the soft hyphens that fall in s kept
# (one at its end where the word goes on after it; hyphens-span-002,
# hyphens-out-of-flow-002)
hyphenin(b: ref Box, s: string, lang: string): string
{
	pre := "";
	(pt, pf) := besidetext(b, -1);
	if(pf > 0)
		for(k := len pt; k > 0 && hwordchar(pt[k-1]); k--)
			pre = pt[k-1:];
	post := "";
	(nt, nf) := besidetext(b, 1);
	if(nf > 0)
		for(m := 0; m < len nt && hwordchar(nt[m]); m++)
			post = nt[0:m+1];
	if(pre != "" && (s == "" || !hwordchar(s[0])))
		pre = "";
	if(post != "" && (s == "" || !hwordchar(s[len s - 1])))
		post = "";
	(mw, ml, mr) := (0, 0, 0);
	if((lim := b.st.hyphlim) != nil)
		(mw, ml, mr) = (lim[0], lim[1], lim[2]);
	if(pre == "" && post == "")
		return hyphen->hyphenatelim(s, lang, mw, ml, mr);
	o := pre + s + post;
	h := hyphen->hyphenatelim(o, lang, mw, ml, mr);
	# h is o with soft hyphens inserted, never beside one of o's own
	r := "";
	e := len pre + len s;
	j := 0;
	for(i := 0; i < len h; i++) {
		if(j < len o && h[i] == o[j]) {
			if(j >= len pre && j < e)
				r[len r] = h[i];
			j++;
		} else if(j > len pre && (j < e || j == e && post != ""))
			r[len r] = h[i];	# inserted before o[j]
	}
	return r;
}

# a character a word goes on through (Hyphen's wordchar)
hwordchar(c: int): int
{
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == 16rAD || c == 16r200D || c >= 16rC0 && c != 16rD7 && c != 16rF7 && c < 16r2000;
}

# the text beside b in its inline content, before (dir -1) or after
# (1): (text, 1) where there is some, (nil, 0) at the content's end
# or what is not text and does not let a word through
besidetext(b: ref Box, dir: int): (string, int)
{
	n := b;
	for(;;) {
		p := n.parent;
		if(p == nil)
			return (nil, 0);
		i := 0;
		while(i < len p.kids && p.kids[i] != n)
			i++;
		for(i += dir; i >= 0 && i < len p.kids; i += dir) {
			(t, f) := edgetext(p.kids[i], dir);
			if(f != 0)
				return (t, f);
		}
		if(p.kind != Kinline)
			return (nil, 0);
		n = p;
	}
}

# the text at k's end nearest b (its last, dir -1; its first, 1):
# 1 with it, 0 where k has none to pass (empty, out of flow), -1 where
# k stops a word
edgetext(k: ref Box, dir: int): (string, int)
{
	if(isoof(k))
		return (nil, 0);
	case k.kind {
	Ktext =>
		if(k.text == "")
			return (nil, 0);
		return (k.text, 1);
	Kinline =>
		i := 0;
		if(dir < 0)
			i = len k.kids - 1;
		for(; i >= 0 && i < len k.kids; i += dir) {
			(t, f) := edgetext(k.kids[i], dir);
			if(f != 0)
				return (t, f);
		}
		return (nil, 0);
	}
	return (nil, -1);
}

textsegs(b: ref Box, st: ref St, fc: ref Typeface, lang: string, space0: int): list of ref Seg
{
	lbmode = st.lbmode;
	lbcjk = cjklang(lang);
	lbkeepall = (st.keepall & 1) != 0;
	r: list of ref Seg;	# reversed
	s := b.text;
	if(st.transform != Style->TTnone)
		s = transform(s, st.transform, space0, lang);
	# a carriage return is a space in every respect (CSS Text 3 §4.1)
	for(k := 0; k < len s; k++)
		if(s[k] == '\r') {
			s = crtospace(s);
			break;
		}
	ws := st.whitespace;
	collapsesp := ws == Style->Wnormal || ws == Style->Wnowrap || ws == Style->Wpreline;
	keepnl := !(ws == Style->Wnormal || ws == Style->Wnowrap);
	nowrap := ws == Style->Wnowrap || ws == Style->Wpre;
	ls := st.letterspacing;
	if(collapsesp)
		s = segbreaks(s, keepnl, cjklang(lang), b);
	# hyphens: auto: a soft hyphen where the language's patterns allow
	# a break in a word, as a browser does with a known language
	# (not under line-break: anywhere, which applies none: Text 3 §5.3,
	# line-break-anywhere-002)
	if(st.hyphens == 2 && st.breakall != 2 && hyphen != nil && lang != nil && lang != Nolang && hyphen->known(lang))
		s = hyphenin(b, s, lang);
	# Thai: between the words a dictionary finds (UAX #14 SA)
	thai: array of byte;
	if(wordbreak != nil && (st.keepall & 7) != 1 && (st.keepall & 7) != 2)	# (keep-all: none either, word-break-keep-all-003)
		thai = wordbreak->breaks(s);
	spl := -1;	# whether the font has ligatures through spaces, once asked
	i := 0;
	zwjnext := 0;	# the word after a soft hyphen between joining letters starts joined
	while(i < len s) {
		c := s[i];
		if(c == '\n' && keepnl) {
			r = ref Seg(ref Item(Ibreak, nil, 0.0, nil, nil, 0, 0, 0, 0, 0, 0.0, 0), 0, 1, 0) :: r;
			i++;
			continue;
		}
		if(isspace(c) && collapsesp) {
			while(i < len s && isspace(s[i]) && !(s[i] == '\n' && keepnl))
				i++;
			if(st.transform & Style->TTfull)	# full-width: the space that is left is an ideographic one
				r = ref Seg(ref Item(Ispace, "　", fc.width("　") + st.wordspacing + ls, nil, nil, nowrap, 0, 0, 0, 0, 0.0, 0), 1, 1, 1) :: r;
			else
				r = ref Seg(ref Item(Ispace, " ", fc.space + st.wordspacing + ls, nil, nil, nowrap, 0, 0, 0, 0, 0.0, 0), 1, 1, 1) :: r;
			continue;
		}
		if(c == ' ' && st.transform & Style->TTfull)
			c = '　';
		if(c == ' ' || c == '\t' || hangsp(c)) {
			# preserved spaces: each is a break opportunity (unless nowrap)
			w := fc.space + st.wordspacing + ls;
			t := " ";
			if(c == '\t') {
				w = fc.space * st.tabsize;
				if(flatblock != nil && flatblock.st != st) {
					# the block container's space, with its letter and
					# word spacing (tab-size-integer-004, tab-size-spacing-001)
					bs := flatblock.st;
					w = (face(bs).space + bs.letterspacing + bs.wordspacing) * st.tabsize;
				} else
					w = (fc.space + st.letterspacing + st.wordspacing) * st.tabsize;
				if(st.tabsize < 0.0)
					w = -st.tabsize;	# a length
				t = "\t";
			} else if(hangsp(c)) {
				# an ideographic space, or another space separator: not
				# collapsible, it keeps its width at a line's end, where
				# it hangs (Text 3 §4.1.3; trailing-ogham-001)
				t = "";
				t[0] = c;
				w = fc.width(t);
				if(w <= 0.0 && c == 16r3000)
					w = st.fontsize;	# no glyph: a fallback font's, an em (hyphens-auto-004)
			}
			r = ref Seg(ref Item(Ispace, t, w, nil, nil, nowrap, 0, 0, 0, 0, 0.0, 0), 0, 0, 1) :: r;
			i++;
			continue;
		}
		if(c == 16r200B) {
			# a zero-width space: a break opportunity that shows nothing
			r = ref Seg(ref Item(Ispace, "", 0.0, nil, nil, nowrap, 0, 0, 0, 0, 0.0, 0), 0, 0, 1) :: r;
			i++;
			continue;
		}
		# a word: up to the next space or break opportunity
		st0 := i;
		while(i < len s && !isspace(s[i]) && s[i] != 16r200B && !hangsp(s[i])) {
			if(i > st0 && thai != nil && int thai[i])
				break;
			if(i > st0 && (s[i] == 16rFFFC || s[i-1] == 16rFFFC))
				break;	# an object replacement character: an object of its own
			if(i > st0 && (s[i-1] != 16rAD || st.hyphens != 0) && lbbreak(s[lbbase(s, i-1, st0)], s[i]))
				break;	# (a soft hyphen is nothing under hyphens: none)
			i++;
			if(s[i-1] == '-' && i < len s && !isspace(s[i]) && i - st0 > 2)
				break;	# break after a hyphen inside a word
		}
		if(i == st0) {
			i++;	# a control character no case above takes (form feed): dropped
			continue;
		}
		# a ligature of the font through the space after it (one that
		# stands for words: font-features-across-space-1) makes the
		# words it takes one, as they are drawn
		if(i + 1 < len s && s[i] == ' ' && !isspace(s[i+1]) && spl < 0)
			spl = fonts->spacelig(fc);	# (asked once a run)
		if(i + 1 < len s && s[i] == ' ' && !isspace(s[i+1]) && spl > 0) {
			# (what follows to 48 characters: a ligature is a few
			# words, and shaping the rest of a paragraph for each
			# word is the square of its length)
			while(i + 1 < len s && s[i] == ' ' && !isspace(s[i+1]) && (k := fc.ligspan(s[st0:i], s[i:min(len s, i + 48)])) > 0) {
				i += k;
				while(i < len s && !isspace(s[i]))
					i++;
			}
		}
		word := noshy(s[st0:i]);	# soft hyphens show nothing unless a line ends there
		# between letters that join, the parts keep their joining
		# forms, either side of a break or not (hyphenate-character-005)
		if(zwjnext && word != "")
			word = "\u200D" + word;
		zwjnext = 0;
		if(word != "" && s[i-1] == 16rAD && st.hyphens != 0 && i < len s && joinedacross(s, i, st0)) {
			word += "\u200D";
			zwjnext = 1;
		}
		if(word == "") {
			if(st.hyphens == 0)
				continue;
			# nothing but soft hyphens: a break opportunity that shows
			# nothing and, unlike a zero-width space, does not come
			# between the letters around it for shaping
			r = ref Seg(ref Item(Ispace, "\u00AD", 0.0, nil, nil, nowrap, 0, 0, 0, 0, 0.0, 0), 0, 0, 1) :: r;
			continue;
		}
		w := tw(fc, word, ls) + ls * real spacedn(word);
		if(word == "\uFFFC" && w <= 0.0)
			w = st.fontsize;	# no glyph: it is not deleted (object-replacement-1), a fallback font's em
		if(st.breakall && !nowrap) {
			# break-all: letters break like ideographs, but punctuation
			# keeps its rules (Text 4 §5.2: no break before a full stop);
			# anywhere: every character
			lbbreakall = st.breakall == 1;
			k0 := 0;
			for(k = 1; k <= len word; k++)
				if(k == len word || st.breakall == 2 || lbbreak(word[k-1], word[k])) {
					ch := word[k0:k];
					r = ref Seg(ref Item(Iword, ch, tw(fc, ch, ls) + ls * real spacedn(ch), nil, nil, 0, 0, 0, 0, 0, 0.0, 0), 0, 0, 1) :: r;
					k0 = k;
				}
			lbbreakall = 0;
		} else if((st.wordspacing != 0.0 || st.align == Style->Ajustify || st.alignlast == Style->Ajustify) && hassep(word)) {
			# (justified, each separator takes a share as a space does:
			# white-space-pre-wrap-justify-002's no-break spaces)
			# word-spacing goes after each word-separator character,
			# a no-break space too (Text 3 §7.1; word-spacing-remove-space-002):
			# each its own word, glued to the one before (no break)
			k0 := 0;
			glue := nowrap;
			for(k = 0; k <= len word; k++)
				if(k == len word || wordsep(word[k])) {
					if(k > k0) {
						ch := word[k0:k];
						r = ref Seg(ref Item(Iword, ch, tw(fc, ch, ls) + ls * real spacedn(ch), nil, nil, glue, 0, 0, 0, 0, 0.0, 0), 0, 0, 1) :: r;
						glue = 1;
					}
					if(k < len word) {
						ch := word[k:k+1];
						r = ref Seg(ref Item(Iword, ch, tw(fc, ch, ls) + ls + st.wordspacing, nil, nil, glue, 0, 0, 0, 0, 0.0, 0), 0, 0, 1) :: r;
						glue = 1;
					}
					k0 = k+1;
				}
		} else
			r = ref Seg(ref Item(Iword, word, w, nil, nil, nowrap, 0, 0, 0, 0, 0.0, 0), 0, 0, 1) :: r;
		if(s[i-1] == 16rAD && st.hyphens != 0)	# the soft hyphen it ended with: a break opportunity whose hyphen shows only at a line's end
			r = ref Seg(ref Item(Ispace, "\u00AD", 0.0, nil, nil, nowrap, 0, 0, 0, 0, 0.0, 0), 0, 0, 1) :: r;
	}
	segs: list of ref Seg;
	for(; r != nil; r = tl r)
		segs = hd r :: segs;
	return segs;
}

# segwidth, with the hyphen a line ending at the soft hyphen after the
# segment would show, if the rest of the word does not fit from x0 by
# avail as well: a piece placed only because it fits without its
# hyphen leaves the line no break (hyphens-auto-005, 4ch with the
# box's fraction: "regu" fitted, "regu-" did not, and "reg-" was lost)
shywidth(il: list of ref Item, x0, avail: real): real
{
	w := segwidth(il);
	rest := 0.0;
	shy: ref Item;
	at := 0;	# past the segment's first word
	for(l := il; l != nil; l = tl l) {
		x := hd l;
		case x.kind {
		Iword =>
			rest += x.w;
			at = 1;
		Iopen or Iclose =>
			rest += x.w;
		Ifloat or Iabs =>
			;
		Ispace =>
			if(x.text != "\u00AD")
				l = nil;
			else if(shy == nil && at)
				shy = x;
		* =>
			l = nil;
		}
		if(l == nil)
			break;
	}
	if(shy == nil || x0 + rest <= avail || shy.face == nil)
		return w;
	return w + shy.face.width(shy.box.st.hyphenchar);
}

# Segments kept by text node: a run's are good while its text, style,
# face and language are what they were (across layouts: a page laid out
# again after a script's change has most of its text as it was).  Some
# nodes make more than one run (::first-letter), each kept.
Tseg: adt {
	text:	string;
	st:	ref St;
	fc:	ref Typeface;
	lang:	string;
	segs:	list of ref Seg;
};
tsegs: array of list of ref Tseg;
tsegdoc: ref Doc;

cachedsegs(b: ref Box, st: ref St, fc: ref Typeface, lang: string): (int, list of ref Seg)
{
	if(tsegdoc != curdoc || b.node >= len tsegs)
		return (0, nil);
	for(l := tsegs[b.node]; l != nil; l = tl l) {
		t := hd l;
		if(t.st == st && t.fc == fc && t.lang == lang && t.text == b.text)
			return (1, t.segs);
	}
	return (0, nil);
}

keepsegs(b: ref Box, st: ref St, fc: ref Typeface, lang: string, segs: list of ref Seg)
{
	if(curdoc == nil)
		return;
	if(tsegdoc != curdoc) {
		tsegs = nil;
		tsegdoc = curdoc;
	}
	if(b.node >= len tsegs) {
		n := array[curdoc.n + curdoc.n/4 + 16] of list of ref Tseg;
		if(tsegs != nil)
			n[0:] = tsegs;
		tsegs = n;
	}
	# (no more than a few: a run whose style keeps changing)
	keep: list of ref Tseg;
	k := 0;
	for(l := tsegs[b.node]; l != nil && k < 3; l = tl l)
		if((hd l).text == b.text || k < 1) {
			keep = hd l :: keep;
			k++;
		}
	tsegs[b.node] = ref Tseg(b.text, st, fc, lang, segs) :: keep;
}

# word-space-transform (Text 4 §8.3): a zero-width space (a <wbr> is
# one) becomes a space, or an ideographic one, unless it is first or
# last on its line, next to a forced break or the block's edges, the
# edges of inline boxes apart.
# The spacing after a character is that of the innermost box holding
# it and the next character (Text 4 §8.2): between boxes of different
# letter-spacing the common ancestor's applies (letter-spacing-
# nesting-001, -002); at a line's end it is trimmed, finish() taking
# it off the last fragment (-end-of-line-001, letter-spacing-200).
# Each text item carries its own box's spacing after its last
# character; this adjusts that and records what is left (tls).
lspass(items: list of ref Item)
{
	for(l := items; l != nil; l = tl l) {
		it := hd l;
		if(it.kind != Iword && it.kind != Ispace || len it.text == 0)
			continue;
		own := it.box.st.letterspacing;
		it.tls = own;
		if(own == 0.0)
			continue;
		for(e := len it.text - 1; e > 0 && clusterext(it.text[e]); e--)
			;	# (its last cluster's base)
		if(cursive(it.text[e])) {
			it.tls = 0.0;	# none after a cursive letter to trim or change
			continue;
		}
		next: ref Item;
		for(nl := tl l; nl != nil && next == nil; nl = tl nl) {
			n := hd nl;
			case n.kind {
			Iword or Ispace =>
				if(len n.text > 0 || n.kind == Iword)
					next = n;
			Iatomic or Ibreak =>
				break;
			}
		}
		if(next == nil)
			continue;	# the paragraph's end: a line's end, trimmed there
		after := commonbox(it.box, next.box).st.letterspacing;
		it.w += after - own;
		it.tls = after;
	}
}

# text-autospace (Text 4 §8.3): an eighth of an em between an
# ideograph and a letter or numeral of another script beside it,
# as spacing after the first of the two, trimmed at a line's end like
# letter spacing (text-autospace-001).
autospacepass(items: list of ref Item)
{
	prev: ref Item;
	rtl: ref Item;	# the first word of the right-to-left run prev ends
	for(l := items; l != nil; l = tl l) {
		it := hd l;
		case it.kind {
		Iword =>
			if(prev != nil && len it.text > 0 && prev.box.st.textautospace == 0 && it.box.st.textautospace == 0) {
				# the characters beside the join, past any combining marks (text-autospace-mixed-001)
				pa := len prev.text - 1;
				while(pa > 0 && bidi != nil && bidi->lbclass(prev.text[pa]) == Bidi->LBCM)
					pa--;
				pc := 0;
				while(pc < len it.text - 1 && bidi != nil && bidi->lbclass(it.text[pc]) == Bidi->LBCM)
					pc++;
				a := prev.text[pa];
				c := it.text[pc];
				# (a letter set upright in vertical text is set as an ideograph: text-autospace-vertical-upright-001)
				if((isideograph(a) && isalnumeral(c) || isalnumeral(a) && isideograph(c)) && !setupright(prev.box) && !setupright(it.box)) {
					sp := real ir(prev.box.st.fontsize/8.0);	# in whole pixels, as a margin of 0.125ic is laid out (text-autospace-elements-005)
					# after a right-to-left run, beside the ideograph:
					# after the run's first word, which is at its
					# ideograph end (text-autospace-mixed-001)
					q := prev;
					if(isideograph(c) && rtl != nil && rtl.box.st.textautospace == 0 && bidi != nil && isrtlclass(bidi->class(a)))
						q = rtl;
					q.w += sp;
					q.tls += sp;
				}
			}
			if(len it.text == 0 || bidi == nil || !isrtlclass(bidi->class(it.text[0])))
				rtl = nil;
			else if(prev == nil || rtl == nil)
				rtl = it;
			prev = it;
			if(len it.text == 0)
				prev = nil;
		Iopen or Iclose =>
			if(it.w != 0.0)
				prev = rtl = nil;
		* =>
			prev = rtl = nil;
		}
	}
}

setupright(b: ref Box): int
{
	wm := b.st.wmode;
	return vert(wm) && wm != Style->WMsrl && wm != Style->WMslr && b.st.torient == 1;	# (no text-orientation in sideways-*: text-autospace-004)
}

isrtlclass(c: int): int
{
	return c == Bidi->R || c == Bidi->AL;
}

# an ideograph as text-autospace sees it: Han, Hiragana, Katakana,
# their radicals and iteration marks; not punctuation
isideograph(c: int): int
{
	return c >= 16r3041 && c <= 16r30FF && c != 16r30FB || c == 16r3005 || c == 16r3007 || c == 16r303B ||
		c >= 16r31F0 && c <= 16r31FF || c >= 16r3400 && c <= 16r4DBF || c >= 16r4E00 && c <= 16r9FFF ||
		c >= 16rF900 && c <= 16rFAFF || c >= 16rFF66 && c <= 16rFF9F || c >= 16r2E80 && c <= 16r2FDF ||
		c >= 16r20000 && c <= 16r3FFFF;
}

# a letter or numeral of a non-ideographic script (Latin, Greek,
# Cyrillic, Arabic, Hebrew letters; decimal digits)
isalnumeral(c: int): int
{
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
		c >= 16rC0 && c <= 16r24F && c != 16rD7 && c != 16rF7 || c >= 16r370 && c <= 16r3FF ||
		c >= 16r400 && c <= 16r52F || c >= 16r5D0 && c <= 16r5EA || c >= 16r620 && c <= 16r64A ||
		c >= 16r660 && c <= 16r669 || c >= 16r6F0 && c <= 16r6F9;
}

# hanging-punctuation first and last (Text 3 §5.3): an opening mark
# that starts the block's content, with nothing but zero-width inline
# box edges before it, hangs before the first line's start edge; a
# closing mark that ends it hangs past the last line's end edge.  The
# marks go in items of their own, flagged, taking no room in the line
# (finish) or the intrinsic sizes.  force-end and allow-end are not
# done yet.
hangpass(items: list of ref Item): list of ref Item
{
	first: ref Item;	# the first text item, and the last
	last: ref Item;
	seen := 0;	# something that takes room came before the first text
	for(l := items; l != nil; l = tl l) {
		it := hd l;
		case it.kind {
		Iword or Ispace =>
			if(it.kind == Ispace && (it.text == " " || it.text == "" || it.text == "\u00AD"))
				continue;	# (collapsible or zero-width: before the first text it is dropped anyway)
			if(!seen)
				first = it;
			seen = 1;
			last = it;
		Iatomic =>
			seen = 1;
			last = nil;
		Ibreak =>
			last = nil;
		}
	}
	# a mark hangs only at the box's very edge: a border or padding of
	# an inline box on that side comes between (the end side being the
	# left in right-to-left text)
	if(first != nil && edged(first.box, !first.box.st.dirrtl))
		first = nil;
	if(last != nil && edged(last.box, last.box.st.dirrtl))
		last = nil;
	fmark, lmark: ref Item;	# the marks split off, to go before first and after last
	if(first != nil && first.kind == Ispace && first.box.st.hangpunct & 1 && hangsep(first.text) && first.text[0] == 16r3000)
		first.hang = 1;	# an ideographic space hangs too (hanging-punctuation-first-002)
	if(first != nil && first.kind == Iword && first.box.st.hangpunct & 1 && hangopen(first.text[0])) {
		if(len first.text > 1) {
			fmark = ref *first;
			fmark.text = first.text[0:1];
			fmark.w = tw(fmark.face, fmark.text, fmark.box.st.letterspacing) + fmark.box.st.letterspacing;
			first.text = first.text[1:];
			first.w = tw(first.face, first.text, first.box.st.letterspacing) + first.box.st.letterspacing * real spacedn(first.text);
			fmark.hang = 1;
		} else
			first.hang = 1;
	}
	if(last != nil && last.kind == Iword && last.box.st.hangpunct & 2 && hangclose(last.text[len last.text - 1])) {
		n := len last.text;
		if(n > 1) {
			lmark = ref *last;
			lmark.text = last.text[n-1:];
			lmark.w = tw(lmark.face, lmark.text, lmark.box.st.letterspacing) + lmark.box.st.letterspacing;
			last.text = last.text[0:n-1];
			last.w = tw(last.face, last.text, last.box.st.letterspacing) + last.box.st.letterspacing * real spacedn(last.text);
			lmark.hang = 2;
			lmark.nowrap = 1;
		} else {
			last.hang = 2;
			last.nowrap = 1;
		}
	}
	if(fmark == nil && lmark == nil)
		return items;
	r: list of ref Item;
	for(l = items; l != nil; l = tl l) {
		it := hd l;
		if(it == first && fmark != nil)
			r = fmark :: r;
		r = it :: r;
		if(it == last && lmark != nil)
			r = lmark :: r;
	}
	o: list of ref Item;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

# does an inline box holding the text box b have a border or padding
# on its left (left 1) or right side?
edged(b: ref Box, left: int): int
{
	for(p := b.parent; p != nil && p.kind == Kinline; p = p.parent) {
		if(left && p.bl + p.pl > 0 || !left && p.br + p.pr > 0)
			return 1;
	}
	return 0;
}

# an opening bracket or quote (Ps, Pi, the ASCII quotes), or the
# ideographic space, which may hang at a line's start
hangopen(c: int): int
{
	case c {
	'(' or '[' or '{' or 16r2018 or 16r201C or 16r00AB or 16r2039 or 16r3008 or 16r300A or 16r300C or 16r300E or
	16r3010 or 16r3014 or 16r3016 or 16r3018 or 16r301A or 16rFF08 or 16rFF3B or 16rFF5B or 16rFF5F or 16rFF62 or
	'\'' or '"' or 16r3000 =>
		return 1;
	}
	return 0;
}

# a closing bracket or quote (Pe, Pf, the ASCII quotes)
hangclose(c: int): int
{
	case c {
	')' or ']' or '}' or 16r2019 or 16r201D or 16r00BB or 16r203A or 16r3009 or 16r300B or 16r300D or 16r300F or
	16r3011 or 16r3015 or 16r3017 or 16r3019 or 16r301B or 16rFF09 or 16rFF3D or 16rFF5D or 16rFF60 or 16rFF63 or
	'\'' or '"' =>
		return 1;
	}
	return 0;
}

# the nearest box holding both a and b
commonbox(a, b: ref Box): ref Box
{
	for(p := a; p != nil; p = p.parent)
		for(q := b; q != nil; q = q.parent)
			if(p == q)
				return p;
	return a;
}

wstpass(items: list of ref Item)
{
	prev: ref Item;	# content before it on the line (past those left alone)
	for(l := items; l != nil; l = tl l) {
		it := hd l;
		case it.kind {
		Iopen or Iclose or Ifloat or Iabs =>
			continue;
		Ibreak =>
			prev = nil;
			continue;
		}
		if(it.kind == Ispace && it.text == "" && it.box.st.wst != 0) {
			# where spaces collapse, a space beside it, or one it has
			# become, takes its place (word-space-transform-007); where
			# they are kept, each is one (-008)
			coll := it.box.st.wst == 1 && collapsible(it.box.st);	# (an ideographic space does not collapse)
			after := 0;
			done := 0;
			nsp: ref Item;	# the space after it
			for(m := tl l; m != nil && !done; m = tl m)
				case (hd m).kind {
				Iopen or Iclose or Ifloat or Iabs =>
					;
				Ibreak =>
					done = 1;
				Ispace =>
					if((hd m).text != "") {
						after = !coll;
						nsp = hd m;
						done = 1;
					}
				* =>
					after = 1;
					done = 1;
				}
			if(prev == nil || coll && prev.kind == Ispace && prev.text != "") {
				# a space on both sides: they are one, with it
				if(coll && prev != nil && nsp != nil && collapsible(nsp.box.st)) {
					nsp.text = "";
					nsp.w = 0.0;
				}
				after = 0;
			}
			if(!after)
				continue;
			if(it.box.st.wst == 1 && !(it.box.st.transform & Style->TTfull)) {	# (full-width makes it an ideographic one, -009)
				it.text = " ";
				it.w = it.face.space + it.box.st.wordspacing;
			} else {
				it.text = "　";
				it.w = it.face.width("　");
			}
		}
		prev = it;
	}
}

# a line under construction
Ln: adt {
	para:	int;			# the paragraph's bidi level
	frags:	list of ref Frag;	# reversed
	x:	real;			# where the next thing goes
	avail:	int;			# right edge, in content coordinates
	left:	int;			# left edge (past left floats)
	content:	int;		# something has been placed
	open:	list of (ref Box, real, int, int);	# inline boxes open on this line: (box, start x, first?, the level of its bidi control)
	indent:	real;		# text-indent (the first line only): content starts this far past the left edge
	floats:	list of ref Box;	# floats met mid-line, placed when the line ends
	below:	list of ref Abs;	# block-level absolutes met mid-line: their static position is under it
	brk:	int;		# ended by a break: a <br>, or a preserved newline (a textarea's, a pre's)
	wstart:	real;		# where the line's run of glyphs began, Nostart before anything is placed (textfrag)
	phase:	real;		# the fraction of a pixel the line's left edge is past ln.left: a float's (bandfrac)
	spwrap:	int;		# the last space placed may break: its own white-space, or one collapsed into it, allows it
	mshift:	int;		# how far an outside marker on it was moved back past the line's own floats
};

Nostart: con -1.0e9;

# the inline formatting state of one block container
Ifc: adt {
	l:	ref L;
	b:	ref Box;
	cw:	int;
	fc:	ref Fctx;
	ox, oy:	int;		# b's border box in fc
	y:	int;		# top of the next line, in b's border box
	strut:	int;		# the block's own line height, for float bands
	ch:	int;		# b's content height if definite, else -1: for floats' percentages
	slack:	real;		# how far its lines may reach past cw and fit: fitslack
	frac:	real;		# how far the next line's top is below y, its fraction: lines' heights summed unrounded
};

# Set ln's edges from the floats beside the line at f.y.
edgesat(f: ref Ifc, ln: ref Ln)
{
	cx := f.ox + f.b.bl + f.b.pl;
	ly := f.oy + f.y;
	(lx, rx) := band(f.fc, ly, ly + nz1(f.strut), cx, cx + f.cw);
	ln.left = lx - cx;
	ln.avail = rx - cx;
	if(ln.x < real ln.left)
		ln.x = real ln.left;
	ln.phase = bandfrac(f.fc, ly, ly + nz1(f.strut), cx);
}

# a line starts past the floats at its left, and its text-indent
linestart(f: ref Ifc, ln: ref Ln)
{
	ln.x = 0.0;
	edgesat(f, ln);
	ln.x = real ln.left + ln.indent;
}

# A tall atomic box reaches floats that the line's strut does not: the
# line keeps clear of them for its whole height (CSS 2.2 §9.5), so it
# narrows to the band at that height, what is on it moving right past a
# float on the left.
tallband(f: ref Ifc, ln: ref Ln, h: int)
{
	if(f.fc == nil || h <= f.strut)
		return;
	cx := f.ox + f.b.bl + f.b.pl;
	ly := f.oy + f.y;
	(lx, rx) := band(f.fc, ly, ly + h, cx, cx + f.cw);
	if(rx - cx < ln.avail)
		ln.avail = rx - cx;
	if(lx - cx > ln.left) {
		shiftline(ln, lx - cx - ln.left);
		ln.left = lx - cx;
	}
}

# move a line's content right by d: its fragments and the inline boxes open on it
shiftline(ln: ref Ln, d: int)
{
	for(fl := ln.frags; fl != nil; fl = tl fl)
		(hd fl).x += d;
	ln.x += real d;
	r: list of (ref Box, real, int, int);
	for(ol := ln.open; ol != nil; ol = tl ol) {
		(ob, ostart, ofirst, olevel) := hd ol;
		r = (ob, ostart + real d, ofirst, olevel) :: r;
	}
	for(ln.open = nil; r != nil; r = tl r)
		ln.open = hd r :: ln.open;
}

# text that may not wrap at all (white-space: pre): its line stays
# beside the floats and overflows them, as Blink lays it (pre-float-001)
preline(it: ref Item): int
{
	return it.kind == Iword && it.box.st.whitespace == Style->Wpre;
}

# Nothing fits beside the floats here: move the (empty) line down past one.
movedown(f: ref Ifc, ln: ref Ln): int
{
	if(f.fc == nil || ln.left == 0 && ln.avail == f.cw)
		return 0;
	n := nextfloat(f.fc, f.oy + f.y);
	if(n < 0)
		return 0;
	f.y = n - f.oy;
	f.frac = 0.0;
	x := ln.x;
	linestart(f, ln);
	# the inline boxes open on it start where it now does (a relative
	# one's content found by its start: block-in-inline-relpos-002)
	d := ln.x - x;
	r: list of (ref Box, real, int, int);
	for(ol := ln.open; ol != nil; ol = tl ol) {
		(ob, ostart, ofirst, olevel) := hd ol;
		r = (ob, ostart + d, ofirst, olevel) :: r;
	}
	for(ln.open = nil; r != nil; r = tl r)
		ln.open = hd r :: ln.open;
	return 1;
}

placepending(f: ref Ifc, ln: ref Ln)
{
	for(fl := rev(ln.floats); fl != nil; fl = tl fl)
		placefloat(f.l, hd fl, f.fc, f.ox + f.b.bl + f.b.pl, f.oy + f.y, f.cw, f.ch, f.ox, f.oy);
	ln.floats = nil;
}

# text-wrap: balance (Text 4 §6.3): the lines are broken at a width
# cut back as far as it can be without one more line, so that they
# come out about equal; each run of lines between forced breaks is
# balanced on its own, and only a run of six lines or fewer (the spec
# lets a UA limit it, and Chromium's limit is six: seven-line runs are
# broken as they come).  The cut is found by bisection, the block laid
# out again each time: what a trial lays out (floats, pending
# absolutes) is put back before the next, and the lines are still
# aligned in their full width.
balancing: int;			# a block is being balanced
balancecuts: array of int;	# the cut per forced-break group, nil when none applies
balancegroup: int;		# the group of the line being laid
balancecount: array of int;	# lines laid per group, nil when not counting
Maxgroups: con 64;		# forced-break groups counted at most
Maxbalance: con 6;		# lines balanced at most (Chromium's)

layinline(l: ref L, b: ref Box, cw, ch: int, fc: ref Fctx, ox, oy: int): int
{
	s0 := inlinestart;	# each layout of it (balancing lays it out several times) starts there
	if(balancing) {
		# a block inside the one being balanced (an inline-block's):
		# laid out plainly, its lines not counted
		(ocuts, ogroup, ocount) := (balancecuts, balancegroup, balancecount);
		balancecuts = nil;
		balancecount = nil;
		inlinestart = s0;
		h := layinline1(l, b, cw, ch, fc, ox, oy);
		(balancecuts, balancegroup, balancecount) = (ocuts, ogroup, ocount);
		return h;
	}
	if(b.st.textwrap != 1 || cw <= 0 || inclamp(b) && nestclamp(b, oy).t0 <= 0) {
		inlinestart = s0;
		return layinline1(l, b, cw, ch, fc, ox, oy);
	}
	balancing = 1;
	(fleft, fright) := (fc.left, fc.right);
	pending := l.pending;
	balancecuts = nil;
	balancecount = array[Maxgroups] of {* => 0};
	balancegroup = 0;
	inlinestart = s0;
	clampcut = 0;
	h0 := layinline1(l, b, cw, ch, fc, ox, oy);
	if(clampcut) {
		# clamped by count: the lines kept are balanced, the ellipsis
		# counted in the last: the narrowest width that keeps the
		# same text (text-wrap-balance-line-clamp-002, -003); where
		# none is narrower they are as they fall (text-wrap-balance-005)
		balancecount = nil;
		# clamped by height: the lines it keeps balanced as though
		# counted, then clamped by height again, which a line made
		# taller may not pass (line-clamp-balance-004)
		if(clampof(b) < 0 && len b.lines >= 2 && len b.lines <= Maxbalance)
			clampforce = len b.lines;
		if(clampof(b) > 0 || clampforce > 0) {
			sig := keptsig(b);
			lo := 0;
			hi := cw;
			cuts := array[Maxgroups] of {* => 0};
			clampbal = 1;
			while(hi - lo > 1) {
				mid := (lo + hi)/2;
				for(g := 0; g < len cuts; g++)
					cuts[g] = mid;
				balancecuts = cuts;
				balancegroup = 0;
				(fc.left, fc.right) = (fleft, fright);
				l.pending = pending;
				inlinestart = s0;
				clampcut = 0;
				layinline1(l, b, cw, ch, fc, ox, oy);
				if(clampcut && keptsig(b) == sig)
					lo = mid;
				else
					hi = mid;
			}
			for(g := 0; g < len cuts; g++)
				cuts[g] = lo;
			balancecuts = cuts;
			balancegroup = 0;
			clampforce = 0;
			(fc.left, fc.right) = (fleft, fright);
			l.pending = pending;
			inlinestart = s0;
			clampcut = 0;
			h0 = layinline1(l, b, cw, ch, fc, ox, oy);
			clampbal = 0;
			balancecuts = nil;
		}
		balancing = 0;
		return h0;
	}
	(k, more) := nestclamp(b, oy);
	if(k > 0 && k <= len b.lines && (k < len b.lines || more)) {
		# in the blocks of a line-clamp container that keeps k of
		# b's lines: those are balanced, the ellipsis counted in the
		# last, and the rest clamped away (line-clamp-balance-002,
		# -006; text-wrap-balance-line-clamp-010)
		(nfb, nfk, nfm) := (nestforcebox, nestforcek, nestforcemore);
		(nestforcebox, nestforcek, nestforcemore) = (b, k, more);
		clampbal = 1;
		(fc.left, fc.right) = (fleft, fright);
		l.pending = pending;
		inlinestart = s0;
		clampcut = 0;
		layinline1(l, b, cw, ch, fc, ox, oy);
		sig := keptsig(b);
		lo := 0;
		hi := cw;
		cuts := array[Maxgroups] of {* => 0};
		while(hi - lo > 1) {
			mid := (lo + hi)/2;
			for(g := 0; g < len cuts; g++)
				cuts[g] = mid;
			balancecuts = cuts;
			balancegroup = 0;
			(fc.left, fc.right) = (fleft, fright);
			l.pending = pending;
			inlinestart = s0;
			clampcut = 0;
			layinline1(l, b, cw, ch, fc, ox, oy);
			if(clampcut && keptsig(b) == sig)
				lo = mid;
			else
				hi = mid;
		}
		(nestforcebox, nestforcek, nestforcemore) = (nfb, nfk, nfm);
		clampbal = 0;
		for(g := 0; g < len cuts; g++)
			cuts[g] = lo;
		balancecuts = cuts;
		balancegroup = 0;
		(fc.left, fc.right) = (fleft, fright);
		l.pending = pending;
		inlinestart = s0;
		clampcut = 0;
		h0 = layinline1(l, b, cw, ch, fc, ox, oy);
		clampcut = 0;
		balancing = 0;
		balancecuts = nil;
		return h0;
	}
	want := balancecount;
	ngroups := balancegroup + 1;
	if(ngroups > Maxgroups)
		ngroups = Maxgroups;
	cuts := array[ngroups] of {* => 0};
	for(g := 0; g < ngroups; g++) {
		if(want[g] < 2 || want[g] > Maxbalance)
			continue;
		lo := 0;
		hi := cw;
		while(hi - lo > 1) {
			mid := (lo + hi)/2;
			cuts[g] = mid;
			balancecuts = cuts;
			balancecount = array[Maxgroups] of {* => 0};
			balancegroup = 0;
			(fc.left, fc.right) = (fleft, fright);
			l.pending = pending;
			inlinestart = s0;
			layinline1(l, b, cw, ch, fc, ox, oy);
			if(balancecount[g] == want[g])
				lo = mid;
			else
				hi = mid;
		}
		cuts[g] = lo;
	}
	balancecuts = cuts;
	balancecount = nil;
	balancegroup = 0;
	(fc.left, fc.right) = (fleft, fright);
	l.pending = pending;
	inlinestart = s0;
	h := layinline1(l, b, cw, ch, fc, ox, oy);
	balancing = 0;
	balancecuts = nil;
	return h;
}

# the line-clamp: auto container whose blocks are being laid out, and
# the content height it keeps
autonest: ref Box;
autonestavail := -1;

# how many of b's lines the line-clamp container whose blocks b is
# among keeps, b at oy from its top, and whether content follows them
# (an ellipsis after the last); 0 where none clamps them
nestclamp(b: ref Box, oy: int): (int, int)
{
	if(isbfc(b))
		return (0, 0);	# (a formatting context of its own is clamped whole, line-clamp-balance-010)
	c: ref Box;
	for(p := b.parent; p != nil; p = p.parent) {
		if(p.kind == Kinline)
			continue;
		if(clampof(p) != 0) {
			c = p;
			break;
		}
		if(isbfc(p))
			return (0, 0);
	}
	if(c == nil)
		return (0, 0);
	if(clampof(c) > 0) {
		(n, nil) := linesbefore(c, b);
		return (clampof(c) - n, contentafter(c, b));
	}
	if(c != autonest || autonestavail < 0)
		return (0, 0);
	lim := c.bt + c.pt + autonestavail - oy - b.bt - b.pt;
	n := 0;
	while(n < len b.lines && b.lines[n].y + b.lines[n].h <= lim)
		n++;
	return (n, 0);
}

# the lines of c's formatting context before b, and whether b is in it
linesbefore(c, b: ref Box): (int, int)
{
	n := 0;
	for(i := 0; i < len c.kids; i++) {
		k := c.kids[i];
		if(k == b)
			return (n, 1);
		if(isabs(k) || k.st.float != Style->Fnone)
			continue;
		if(within(b, k)) {
			(m, nil) := linesbefore(k, b);
			return (n + m, 1);
		}
		if(clampable(k))
			n += clampcount(k);
		else if(!k.inl && clampwhole(k))
			n++;
	}
	return (n, 0);
}

# something in flow with content follows b in c
contentafter(c, b: ref Box): int
{
	for(q := b; q != nil && q != c; q = q.parent) {
		p := q.parent;
		if(p == nil)
			break;
		after := 0;
		for(i := 0; i < len p.kids; i++) {
			k := p.kids[i];
			if(k == q) {
				after = 1;
				continue;
			}
			if(after && !isabs(k) && k.st.float == Style->Fnone && (k.kids != nil || k.kind == Ktext || k.kind == Kreplaced))
				return 1;
		}
	}
	return 0;
}

nestforcebox: ref Box;	# a block clamped by its container while it is balanced
nestforcek := 0;	# at so many lines
nestforcemore := 0;	# with an ellipsis after the last even if it is its last

clampforce := 0;	# the lines line-clamp: auto keeps while they are balanced
clampbal := 0;	# balancing a clamped block's lines: the ellipsis too goes within the cut

# how much text b's lines hold, ellipses aside: whether two layouts of
# a clamped block keep the same
keptsig(b: ref Box): int
{
	n := 0;
	for(i := 0; i < len b.lines; i++) {
		fr := b.lines[i].frags;
		for(j := 0; j < len fr; j++)
			if(fr[j].kind == Ftext && fr[j].text != b.st.bellipsis) {
				t := fr[j].text;
				for(k := 0; k < len t; k++)
					if(!iswhite(t[k]))
						n++;	# (blanks come and go where lines break)
			}
	}
	return n;
}

# the width a line may fill before it breaks: less the balancing cut
cutavail(ln: ref Ln): real
{
	if(balancecuts != nil && balancegroup < len balancecuts)
		return real (ln.avail - balancecuts[balancegroup]);
	return real ln.avail;
}

# The items of b's lines: its inline content flattened and passed
# through white space, letter spacing, hanging and autospace
lineitems(b: ref Box): list of ref Item
{
	items := flatten(b);
	wstpass(items);
	lspass(items);
	items = hangpass(items);
	autospacepass(items);
	return items;
}

layinline1(l: ref L, b: ref Box, cw, ch: int, fc: ref Fctx, ox, oy: int): int
{
	flatcw = cw;
	items := lineitems(b);
	fl := firstlinest(b);
	if(fl != nil && flfont(fl, b.st)) {
		# ::first-line's font: the first line's items are measured in
		# it (CSS 2.2 §5.12.1), so a trial lays out the items made
		# in that font as far as the first line's end, and the lines
		# are those items to there and the element's own after it
		flitems := firstlineitems(b, fl);
		if(len flitems == len items) {
			s0 := inlinestart;
			(fleft, fright) := (fc.left, fc.right);
			pending := l.pending;
			(ocount, ogroup, ocut) := (balancecount, balancegroup, clampcut);
			if(ocount != nil)
				balancecount = array[len ocount] of int;
			flend = -1;
			flprobe = 1;
			{
				layitems(l, b, flitems, cw, ch, fc, ox, oy);
			} exception {
			* =>
				flend = -2;
			}
			flprobe = 0;
			if(ocount != nil)
				balancecount[0:] = ocount;
			balancecount = ocount;
			(balancegroup, clampcut) = (ogroup, ocut);
			(fc.left, fc.right) = (fleft, fright);
			l.pending = pending;
			inlinestart = s0;
			if(flend == -1)
				items = flitems;	# the whole of it on one line
			else if(flend >= 0) {
				r: list of ref Item;
				i := 0;
				for(a := flitems; a != nil && i < flend; a = tl a) {
					r = hd a :: r;
					i++;
				}
				rest := items;
				for(i = 0; i < flend && rest != nil; i++)
					rest = tl rest;
				for(; r != nil; r = tl r)
					rest = hd r :: rest;
				items = rest;
			}
		}
	}
	return textfit(b, layitems(l, b, items, cw, ch, fc, ox, oy));
}

# ::first-line's trial: the number of items on the first line, -1 when
# all fit on it, -2 when it ended within one (an item split)
flprobe := 0;
flend := -1;

# whether a ::first-line style sets a font other than the element's
flfont(fl, st: ref St): int
{
	return fl.family != st.family || fl.fontsize != st.fontsize || fl.weight != st.weight ||
		fl.fontstyle != st.fontstyle || fl.smallcaps != st.smallcaps ||
		fl.letterspacing != st.letterspacing || fl.wordspacing != st.wordspacing || fl.transform != st.transform ||
		fl.synth != st.synth || !lhsame(fl.lineheight, st.lineheight);	# (its line's height: grid-item-first-line-001)
}

lhsame(a, b: Len): int
{
	return a.kind == b.kind && a.px == b.px && a.pct == b.pct && a.e == b.e;
}

# b's line items with the font of ::first-line: the inline boxes and
# text in b take its font where they inherit the element's
firstlineitems(b: ref Box, fl: ref St): list of ref Item
{
	saved: list of (ref Box, ref St);
	saved = flswap(b, b.st, fl, saved);
	items: list of ref Item;
	{
		items = lineitems(b);
	} exception {
	* =>
		items = nil;
	}
	for(; saved != nil; saved = tl saved)
		(hd saved).t0.st = (hd saved).t1;
	return items;
}

flswap(b: ref Box, est, fl: ref St, saved: list of (ref Box, ref St)): list of (ref Box, ref St)
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.kind != Kinline && k.kind != Ktext && k.kind != Kbr)
			continue;
		saved = (k, k.st) :: saved;
		m := ref *k.st;
		if(m.family == est.family)
			m.family = fl.family;
		if(m.fontsize == est.fontsize)
			m.fontsize = fl.fontsize;
		if(m.weight == est.weight)
			m.weight = fl.weight;
		if(m.fontstyle == est.fontstyle)
			m.fontstyle = fl.fontstyle;
		if(m.smallcaps == est.smallcaps)
			m.smallcaps = fl.smallcaps;
		if(m.letterspacing == est.letterspacing)
			m.letterspacing = fl.letterspacing;
		if(m.wordspacing == est.wordspacing)
			m.wordspacing = fl.wordspacing;
		if(m.transform == est.transform)
			m.transform = fl.transform;
		if(m.synth == est.synth)
			m.synth = fl.synth;	# (font-synthesis-weight-first-line)
		if(lhsame(m.lineheight, est.lineheight))
			m.lineheight = fl.lineheight;	# (grid-item-first-line-001)
		k.st = m;
		if(k.kind == Kinline)
			saved = flswap(k, est, fl, saved);
	}
	return saved;
}

# an anonymous block after its parent's first child: its first line is
# not the element's first formatted line, and is not indented (CSS 2.2
# §16.1; text-indent-length-002)
anonafter(b: ref Box): int
{
	p := b.parent;
	if(b.node != 0 || b.kind != Kblock || p == nil || p.kind != Kblock && p.kind != Kcell || b.st.indenteach & 1)
		return 0;
	for(i := 0; i < len p.kids; i++) {
		k := p.kids[i];
		if(isoof(k))
			continue;
		return k != b;
	}
	return 0;
}

# the lines of the block being laid out that a forced break ended
brklines: list of ref Line;

# the ends of inline boxes right after a forced break end them on the
# break's line, as Blink has it: what is left of them, their end
# padding, is not a line of its own (content-175)
closesbeforebreak(items: list of ref Item): list of ref Item
{
	for(l := items; l != nil; l = tl l)
		if((hd l).kind == Ibreak && tl l != nil && (hd tl l).kind == Iclose)
			break;
	if(l == nil)
		return items;
	r: list of ref Item;
	for(l = items; l != nil; l = tl l) {
		if((hd l).kind != Ibreak) {
			r = hd l :: r;
			continue;
		}
		brk := hd l;
		while(tl l != nil && (hd tl l).kind == Iclose) {
			l = tl l;
			r = hd l :: r;
		}
		r = brk :: r;
	}
	o: list of ref Item;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

layitems(l: ref L, b: ref Box, items: list of ref Item, cw, ch: int, fc: ref Fctx, ox, oy: int): int
{
	brklines = nil;
	st := b.st;
	lines: list of ref Line;
	f := ref Ifc(l, b, cw, fc, ox, oy, b.bt + b.pt, ir(lineheight(st, face(st))), ch, fitslack(b, cw), inlinestart);
	inlinestart = 0.0;
	x0 := b.bl + b.pl;
	para := 0;
	joinruns(items);
	(items, para) = bidiitems(b, items);
	items = closesbeforebreak(items);
	ln := ref Ln(para, nil, 0.0, cw, 0, 0, nil, real res(st.indent, cw), nil, nil, 0, Nostart, 0.0, 0, 0);
	if(anonafter(b) || st.indenteach & 2)
		ln.indent = 0.0;	# (hanging: the first line is not indented, the rest are)
	linestart(f, ln);
	first := 1;
	relaxed := 0;	# keep-all relaxed to normal breaking, where the text had no other break
	avoidon := 0;	# a box of wrap-inside: avoid is among them
	for(al := items; al != nil; al = tl al)
		if((hd al).kind == Iopen && (hd al).box.st.wrapavoid) {
			avoidon = 1;
			break;
		}
	opened: list of ref Box;	# inline boxes open, outermost last
	iidx := -1;	# (::first-line's trial counts the items)
	flbad := 0;
	prevkind := -1;
	for(il := items; il != nil; il = tl il) {
		it := hd il;
		iidx++;
		if(flprobe && !first) {
			flend = iidx - 1;
			if(prevkind == Ibreak)
				flend = iidx;
			if(flbad)
				flend = -2;
			return 0;
		}
		prevkind = it.kind;
		case it.kind {
		Iopen =>
			ln.open = (it.box, ln.x, 1, it.level) :: ln.open;
			opened = it.box :: opened;
			ln.x += it.w;
			if(it.w > 0.0 || it.box.bl + it.box.pl > 0)
				ln.content = 1;	# margin, border or padding: not a phantom line (CSS 2.2 §9.4.2), even with a negative margin taking the width back (margin-right-114)
		Iclose =>
			ln.x += it.w;
			if(it.w > 0.0 || it.box.br + it.box.pr > 0)
				ln.content = 1;
			fr := span(ln, it.box, 1);
			fr.level = it.level;
			ln.frags = fr :: ln.frags;
			opened = removebox(opened, it.box);
		Ispace =>
			if(!ln.content && it.text == " " && collapsible(it.box.st))
				continue;
			w := tabw(ln, it);
			if(it.box.st.whitespace == Style->Wbreakspaces && !it.nowrap && ln.content && ln.x + w > cutavail(ln) + 0.5) {
				# break-spaces: a space never hangs, and the opportunity
				# is after it, so one that does not fit wraps, taking the
				# word before it along when something it could break
				# from precedes that word (Text 3 §4.1.3, §5.4.2)
				word: ref Frag;
				wrap := 1;
				prev := ln.frags;
				while(prev != nil && (hd prev).kind == Fspan)
					prev = tl prev;
				if(it.box.st.breakall != 2 && prev != nil && (hd prev).kind == Ftext && !isblankrun((hd prev).text) && !hangsep((hd prev).text)) {
					# after a word: that goes too, or nothing does when
					# the word starts the line, unless overflow-wrap
					# lets the space break from it (line-break: anywhere
					# breaks before the space itself; break-spaces-
					# before-first-char-002, -012)
					wrap = it.box.st.anywhere != 0;
					for(fl := tl prev; fl != nil; fl = tl fl)
						if((hd fl).kind == Ftext) {
							word = hd prev;
							wrap = 1;
							break;
						}
				}
				if(wrap) {
					if(word != nil)
						flbad = 1;
					if(word != nil) {
						ln.frags = removefrag(ln.frags, word);
						ln.x -= real word.w;
					}
					lines = endline(f, ln, x0, first, 0) :: lines;
					first = 0;
					ln = newline(f, ln, opened);
					if(word != nil) {
						word.x = ir(ln.x);
						ln.frags = word :: ln.frags;
						ln.x += real word.w;
						ln.content = 1;
					}
					w = tabw(ln, it);
				}
			}
			if(hangsep(it.text) && hangable(it.box.st) && !it.nowrap && ln.content && ln.x + w > cutavail(ln) + 0.5 && afterspace(ln) && wordafter(tl il)) {
				# other space separators after a collapsible space: the
				# opportunity is between them (UAX 14's SP ÷), so the run
				# that does not fit starts the next line, hanging there
				# (hyphens-auto-004)
				lines = endline(f, ln, x0, first, 0) :: lines;
				first = 0;
				ln = newline(f, ln, opened);
				w = tabw(ln, it);
			}
			if(it.box.st.whitespace == Style->Wpre && it.text == "\t" && ln.content && ln.x + w > cutavail(ln) + 0.5 && spacebefore(ln, it)) {
				# a preserved tab neither hangs nor wraps in pre text,
				# but the space of wrapping text before it may end the
				# line, and it moves to the next (pre-tab-001)
				lines = endline(f, ln, x0, first, 0) :: lines;
				first = 0;
				ln = newline(f, ln, opened);
				w = tabw(ln, it);
			}
			if(it.text == "" && ln.content && !it.nowrap && (ln.x > cutavail(ln) + 0.5 || ln.x + zwahead(tl il) > cutavail(ln) + 0.5)) {
				# a zero width space after preserved spaces that
				# overflow: the line breaks here, and they hang at
				# its end (letter-spacing-201)
				lines = endline(f, ln, x0, first, 0) :: lines;
				first = 0;
				ln = newline(f, ln, opened);
			}
			fr := textfrag(ln, it);
			fr.w = ir(w);
			ln.frags = fr :: ln.frags;
			ln.spwrap = !it.nowrap;
			ln.x += w;
			if(it.hang == 1)
				ln.x -= w;	# a hanging mark takes no room (finish moves it before the start edge)
			if(!collapsible(it.box.st) || hangsep(it.text))
				ln.content = 1;	# preserved white space is content; so is an ideographic space, which hangs but is never removed (trailing-ideographic-space-023)
		Iword =>
			if(it.box.kind == Kmarker && !it.box.st.listinside) {
				fr := textfrag(ln, it);
				# a string split into runs by its directions: each
				# before the rest of it (list-style-type-string-007)
				mw := it.w;
				for(ml := tl il; ml != nil && (hd ml).box == it.box && (hd ml).kind == Iword; ml = tl ml)
					mw += (hd ml).w;
				fr.x = ir(ln.x - mw);
				fr.fx = ln.x - mw - real fr.x;	# its glyphs end where the content starts, unrounded (list-style-type-string-002)
				fr.wfx = 0.0;
				if(it.box.img != nil)
					fr.x = ir(ln.x) - it.box.iw - 7;	# Blink's: the image's width and 7px before the content
				else if(symbolmarker(it.box) && it.face != nil)
					fr.x = ir(ln.x) - (int it.face.ascent*2/3 + 8);	# Blink's place for a bullet: two-thirds of the ascent and 8px before the content
				ln.frags = fr :: ln.frags;
				ln.content = 1;
				continue;
			}
			gt := gluetail(il);	# a no-break space that ends the line hangs
			if(avoidon && ln.content)
				segavoid = brkdepth(ln, it);
			segx0 = ln.x - gt;
			brk := it.hang != 2 && ln.content && gt < it.w && ln.x + shywidth(il, ln.x - gt, cutavail(ln) + rmax(FITSLACK, f.slack)) - gt > cutavail(ln) + rmax(FITSLACK, f.slack) && !endhangs(ln, il) && (!it.nowrap || spacebefore(ln, it) || wordbefore(ln, it)) && canbreak(ln, it);
			segx0 = -1.0;
			segavoid = -1;
			if(brk) {
				mv := takeopens(ln);
				hyphenate(ln);
				lines = endline(f, ln, x0, first, 0) :: lines;
				first = 0;
				ln = newline(f, ln, opened);
				putopens(ln, mv, l, f.y);
			} else if(ln.content && !it.nowrap && it.face != nil && ln.x + it.w > real ln.avail + rmax(0.01, f.slack) && !canbreak(ln, it)) {
				# a word that runs on from what is on the line, with no
				# break between them, overflows: overflow-wrap breaks it
				# where it must, filling the line, or, ending a run that
				# may break anywhere, before it (Text 3 §5.5;
				# overflow-wrap-anywhere-010, -span-001, -inline-004)
				room := real ln.avail + rmax(0.01, f.slack) - ln.x;
				if(it.box.st.anywhere && (c1 := clusterend(it.text, 0)) < len it.text && it.face.width(it.text[0:c1]) <= room) {
					(head, tail) := splitword(it, room);
					flbad = 1;
					ln.frags = textfrag(ln, head) :: ln.frags;
					ln.x += head.w;
					lines = endline(f, ln, x0, first, 0) :: lines;
					first = 0;
					ln = newline(f, ln, opened);
					il = it :: tail :: tl il;
					continue;
				}
				if(it.box.st.anywhere || anywherebefore(ln)) {
					mv := takeopens(ln);
					lines = endline(f, ln, x0, first, 0) :: lines;
					first = 0;
					ln = newline(f, ln, opened);
					putopens(ln, mv, l, f.y);
				}
			}
			# a word that would end the line at a soft hyphen: its
			# hyphen too must fit beside the floats, or the line goes
			# below them (hyphens-vs-float-clearance-001)
			hw := 0.0;
			if(!ln.content && tl il != nil && (sh := hd tl il).text == "\u00AD" && sh.face != nil && sh.box.st.hyphens != 0 && ln.x + it.w <= real ln.avail + rmax(0.01, f.slack)) {
				hc := sh.box.st.hyphenchar;
				if(hc == nil)
					hc = "-";
				hw = sh.face.width(hc);
			}
			while(!ln.content && ln.x + it.w + hw > real ln.avail + rmax(0.01, f.slack) && !preline(it) && movedown(f, ln))
				;
			# (with the slack the breaking above has: a box shrunk to its
			# text fits it; rustdoc's Option<T>, 86.4px in an inline-block
			# of 86 under overflow-wrap: anywhere, was split before >)
			if(!ln.content && ln.x + it.w > real ln.avail + rmax(0.01, f.slack) && (it.box.st.anywhere || keptall(it) && (relaxed || first && !laterbreak(tl il))) && len it.text > 1 && !it.nowrap) {
				# (keep-all is relaxed to normal breaking when the text has no
				# other opportunity, as browsers do: overflow-wrap-normal-keep-all-001;
				# not for the last phrase of text that had: word-break-keep-all-001)
				# overflow-wrap: break the word where it must, if the
				# text wraps at all (Text 3 §5.5)
				(head, tail) := splitword(it, real ln.avail + rmax(0.01, f.slack) - ln.x);
				if(head != nil) {
					flbad = 1;
					relaxed = keptall(it);
					ln.frags = textfrag(ln, head) :: ln.frags;
					ln.x += head.w;
					ln.content = 1;
					lines = endline(f, ln, x0, first, 0) :: lines;
					first = 0;
					ln = newline(f, ln, opened);
					il = it :: tail :: tl il;	# the loop steps on to the rest
					continue;
				}
			}
			ln.frags = textfrag(ln, it) :: ln.frags;
			ln.x += it.w;
			if(it.hang == 1)
				ln.x -= it.w;	# a hanging mark takes no room (finish moves it before the start edge)
			ln.content = 1;
		Iatomic =>
			k := it.box;
			layatomic(l, k, cw, f.ch);
			w := k.ml + k.w + k.mr;
			ah := k.mt + k.h + k.mb;
			# its margins' fractions too, as an inline-block's are kept
			# (flexbox-justify-content-horiz-001-ref: calc(140px / 3));
			# what it takes on the line unrounded, which is what must fit
			# (56.5px and 137.5px boxes fill 200px: flexbox-mbp-horiz-001-ref)
			mlf := mfrac(k.st.ml, k.ml, cw);
			mrf := mfrac(k.st.mr, k.mr, cw);
			wr := real w + atomfrac(k) + mlf + mrf;
			tallband(f, ln, ah);
			if(ln.content && ln.x + wr > cutavail(ln) + rmax(0.01, f.slack) && atomicbreak(ln, k))  {
				mv := takeopens(ln);
				lines = endline(f, ln, x0, first, 0) :: lines;
				first = 0;
				ln = newline(f, ln, opened);
				putopens(ln, mv, l, f.y);
				tallband(f, ln, ah);
			}
			while(!ln.content && ln.x + wr > real ln.avail + rmax(0.01, f.slack) && movedown(f, ln))
				tallband(f, ln, ah);
			runstart(ln);
			px := ln.x + real k.ml + mlf;	# its border box's left edge, unrounded, rounded once
			# a width of its own with a fraction: both edges rounded, as
			# browsers snap a box to pixels (flexbox-mbp-horiz-001-ref)
			if((af := atomfrac(k)) != 0.0 && boxfrac(k) == 0.0) {
				sw := ir(px + real k.w + af) - ir(px);
				if(sw == k.w - 1 || sw == k.w + 1)
					k.w = sw;
			}
			fr := ref Frag(Fatomic, ir(px), 0, k.w, k.h, 0, k, nil, nil, 0, 0, 0, 0, it.level, 0, 0, px - real ir(px), ln.wstart - real ir(ln.wstart), 0.0, 0);
			ln.frags = fr :: ln.frags;
			ln.x += wr;	# the fractions it was rounded by go on
			ln.content = 1;
		Ifloat =>
			tx := ln.x;
			if(ln.frags != nil && (hd ln.frags).kind == Ftext && (hd ln.frags).text == " " && collapsible((hd ln.frags).box.st))
				tx = real (hd ln.frags).x;	# a trailing space goes at the line's end: the float may have its room
			if(ln.floats == nil && (!ln.content || real floatwidth(it.box, cw, f.ch) + gluedafter(tl il) <= real ln.avail - tx + 0.01)) {
				# on this line: at its top, beside what is on it already
				# (CSS 2.2 §9.5.1 rules 4 and 7); not when an earlier one
				# went below the line, which it may not be above (rule 5;
				# floats-placement-vertical-003)
				oldleft := ln.left;
				oldx := ln.x;
				oldphase := ln.phase;
				placefloat(l, it.box, fc, ox + x0, oy + f.y, cw, f.ch, ox, oy);
				edgesat(f, ln);
				if(ln.left > oldleft)
					for(ml := ln.frags; ml != nil; ml = tl ml) {
						# an outside marker stays where the item's
						# content box starts: a float of the content's
						# own does not move it (outside-marker-with-float-in-content)
						mf := hd ml;
						if(mf.kind == Ftext && mf.box.kind == Kmarker && !mf.box.st.listinside) {
							mf.x -= ln.left - oldleft;
							ln.mshift += ln.left - oldleft;
						}
					}
				if(ln.left > oldleft && !ln.content) {
					# a left float before any content: the line's start,
					# with its indent and open edges, moves right past it
					ln.x = oldx + real (ln.left - oldleft);
				} else if(ln.left > oldleft) {
					# a left float: the line's content moves right past it
					# (edgesat may have put ln.x at the float's edge already,
					# as for an empty line: floats-placement-vertical-001a)
					# and its glyphs by the float's fraction too
					d := ln.left - oldleft;
					dp := ln.phase - oldphase;
					for(fl := ln.frags; fl != nil; fl = tl fl) {
						(hd fl).x += d;
						(hd fl).wfx -= dp;
					}
					ln.x = oldx + real d + dp;	# (what follows has the fraction in its place)
					if(ln.wstart > Nostart)
						ln.wstart += real d;
					r: list of (ref Box, real, int, int);
					for(ol := ln.open; ol != nil; ol = tl ol) {
						(ob, ostart, ofirst, olevel) := hd ol;
						r = (ob, ostart + real d, ofirst, olevel) :: r;
					}
					for(ln.open = nil; r != nil; r = tl r)
						ln.open = hd r :: ln.open;
				}
			} else
				ln.floats = it.box :: ln.floats;	# after this line
		Iabs =>
			if(it.box.st.wasinline) {
				# an inline-level box's static position is where it
				# would have been on the line: a fragment of no width
				# marks the place through alignment and reordering
				mlev := it.level;
				if(!ln.content && mlev > ln.para)
					mlev = ln.para;	# a neutral at the line's start: the paragraph's direction (UAX #9 N1, sos; text-indent-with-absolute-pos-child)
				mark := ref Frag(Ftext, ir(ln.x), 0, 0, 0, 0, it.box, "", face(it.box.st), 0, 0, 0, 0, mlev, 0, 0, 0.0, 0.0, 0.0, 0);
				ln.frags = mark :: ln.frags;
				pend(l, ref Abs(it.box, cbof(l, it.box), b, x0 + ir(ln.x), f.y, mark, b.st.dirrtl, nil, icbof(it.box), 0, 0, nil));
			} else {
				# a block-level one's is where a block would go: the
				# start of this line, or under it once content is on it
				a := ref Abs(it.box, cbof(l, it.box), b, staticx(b), f.y, nil, b.st.dirrtl, nil, icbof(it.box), 0, 0, nil);
				if(ln.content)
					ln.below = a :: ln.below;
				pend(l, a);
				if(ln.open != nil)	# (in an inline box: it holds the box's first fragment here, takeopens)
					ln.frags = ref Frag(Ftext, ir(ln.x), 0, 0, 0, 0, it.box, "", face(it.box.st), 0, 0, 0, 0, it.level, 0, 0, 0.0, 0.0, 0.0, 0) :: ln.frags;
			}
		Ibreak =>
			ln.content = 1;
			ln.brk = 1;
			lines = endline(f, ln, x0, first, 1) :: lines;
			first = 0;
			if(it.box != nil && it.box.st.clear != Style->Cnone) {
				# <br clear>: the next line below the floats it clears
				c := clearance(f.fc, it.box.st.clear) - f.oy;
				if(c > f.y) {
					f.y = c;
					f.frac = 0.0;
				}
			}
			ln = newline1(f, ln, opened, 1);
			ln.content = 0;
			balancegroup++;
			if(tl il != nil)
				ln.para = (hd tl il).para;	# the next paragraph's level
		}
	}
	if(flprobe) {
		if(!first) {
			flend = iidx;	# (the last item ended it)
			if(prevkind == Ibreak)
				flend = iidx + 1;
			if(flbad)
				flend = -2;
		}
		return 0;
	}
	# a last line of nothing but white space and empty inline boxes is
	# a phantom: no height (the inline boxes' edges were content above)
	if(ln.content)
		lines = endline(f, ln, x0, first, 1) :: lines;
	else {
		placepending(f, ln);
		# the marks of absolutes on a phantom line, which is never
		# aligned: at its start, the right of a right-to-left one
		# (text-indent-with-absolute-pos-child)
		al := st.align;
		if(st.alignlast != Style->Aauto)
			al = st.alignlast;
		rstart := ln.para % 2 == 1 && (al == Style->Astart || al == Style->Ajustify || al == Style->Aright);
		for(fl := ln.frags; fl != nil; fl = tl fl) {
			if(rstart)
				(hd fl).x = ln.avail + ln.left - (hd fl).x;
			(hd fl).x += x0;
		}
	}
	a := array[len lines] of ref Line;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd lines;
		lines = tl lines;
	}
	b.lines = a;
	if(st.tgalign != 0)
		groupalign(b, a, x0, cw);
	inlineend = f.frac;
	if(len a > 0) {
		n := clampof(b);
		if(b == nestforcebox)
			n = nestforcek;
		else if(n < 0 && clampforce > 0)
			n = clampforce;
		else if(n < 0)
			n = autoclamp(b, a);
		else if(n > 0 && b.st.wbox & Style->WBclampht) {
			# line-clamp's count, and its height too (line-clamp-041)
			m := autoclamp(b, a);
			if(m > 0 && m < n)
				n = m;
		}
		if(n == 0 && len a > 0 && b == autoclampbox) {
			b.lines = nil;	# not a line fits (line-clamp-auto-011)
			return 0;
		}
		clamped := n > 0 && (len a > n || b == nestforcebox && nestforcemore);
		# text-overflow on the lines line-clamp does not end
		# (line-clamp-with-text-overflow-string-003)
		eb := ellipsisbox(b);
		if(eb.st.ellipsis && eb.st.overflowx != Style->Ovisible && !editing(eb))
			for(i = 0; i < len a && !(clamped && i >= n-1); i++)
				ellipsize(b, a[i], a[i].right + scrollsetx(eb), 0);	# at a float's edge (text-overflow-006), the box's scrolled edge (text-overflow-string-in-textarea-scrolled)
		if(clamped) {
			# line-clamp: the content ends with the nth line, which
			# ends with an ellipsis, and the lines after it are
			# discarded (Overflow 4 §4), -webkit-line-clamp's too
			# (webkit-line-clamp-040)
			softstart := 0;
			if(n > 1) {
				softstart = 1;
				for(bl := brklines; bl != nil; bl = tl bl)
					if(hd bl == a[n-2])
						softstart = 0;
			}
			ellipsize(b, a[n-1], a[n-1].right, 1 + softstart);
			if(eb.st.ellipsis && eb.st.overflowx != Style->Ovisible)
				ellipsize(b, a[n-1], a[n-1].right, 0);	# the block ellipsis is content text-overflow may cut (line-clamp-with-text-overflow-first-character-001)
			bareellipsis(b, a[n-1]);
			b.lines = a[0:n];
			clampcut = 1;
			clampfloats(b, a[n-1].y + a[n-1].h);
			return a[n-1].y + a[n-1].h - b.bt - b.pt;
		}
	}
	return f.y - b.bt - b.pt;
}

clampcut := 0;	# line-clamp has just cut a block's lines

allspaces(t: string): int
{
	for(i := 0; i < len t; i++)
		if(t[i] != ' ' && t[i] != '\t' && !hangsp(t[i]))
			return 0;
	return 1;
}

# a clamped line the block ellipsis has cut: the inline boxes whose
# content went go with it, and when what stays sits on the baseline the
# line is as tall as that and the block's strut (block-ellipsis-018,
# line-clamp-auto-041); it never grows
# where an ellipsis's glyphs go on line ln: as its text's do (the
# placement loop), about a vertical line's central baseline, turned
# over in vertical-lr (text-overflow-ellipsis-vertical-001, -rtl-001)
ellipsisy(b: ref Box, ln: ref Line, fc: ref Typeface): (int, int)
{
	c := central(b, fc);
	if(c == 0.0 && !turnedlines(b))
		return (ir(real ln.base - fc.ascent), ln.base);
	y := ir(real ln.base + c - fc.ascent);
	if(turnedlines(b))
		y = ir(real ln.base - c - fc.descent);
	return (y, y + ir(fc.ascent));
}

bareellipsis(b: ref Box, ln: ref Line)
{
	ef: ref Frag;
	for(i := 0; i < len ln.frags; i++)
		if(ln.frags[i].kind == Ftext && ln.frags[i].first == 2)
			ef = ln.frags[i];
	if(ef == nil)
		return;
	fc := face(b.st);
	lh := lineheight(b.st, fc);
	asc := fc.ascent + (lh - (fc.ascent + fc.descent)) / 2.0;
	desc := lh - asc;
	kept: list of ref Frag;
	for(i = 0; i < len ln.frags; i++) {
		f := ln.frags[i];
		if(f.kind == Ftext && f.first != 2 && allspaces(f.text))
			continue;	# blanks left beside it
		case f.kind {
		Fatomic =>
			return;
		Ftext or Fspan =>
			if(f.first != 2) {
				if(!onbaseline(f.box, b) || f.face == nil && f.kind == Ftext)
					return;
				st := f.box.st;
				ff := f.face;
				if(f.kind == Fspan)
					ff = face(st);
				if(f.kind == Ftext && f.box.kind == Ktext && f.box.parent != nil)
					st = f.box.parent.st;
				l := lineheight(st, ff);
				a := ff.ascent + (l - (ff.ascent + ff.descent)) / 2.0;
				if(a > asc)
					asc = a;
				if(l - a > desc)
					desc = l - a;
			}
		}
		kept = f :: kept;
	}
	h := ir(asc + desc);
	if(h >= ln.h - 1)
		return;	# (not for a rounding: only where something tall went)
	nb := ln.y + ir(asc);
	d := nb - ln.base;
	a := array[len kept] of ref Frag;
	for(i = len a - 1; i >= 0; i--) {
		a[i] = hd kept;
		kept = tl kept;
		a[i].y += d;
		if(a[i].kind == Ftext)
			a[i].base += d;
	}
	ln.base = nb;
	ln.h = h;
	ln.frags = a;
}

# whether b and the inline boxes it is in, up to the block c, are on
# the baseline
onbaseline(b, c: ref Box): int
{
	for(; b != nil && b != c; b = b.parent)
		if(b.kind != Ktext && b.st.valign != Style->VAbaseline)
			return 0;
	return 1;
}

# b is in the formatting context of a container that line-clamp cuts
# by count, below it: its lines are not balanced, as the container's
# own are not when cut (line-clamp-balance-002); line-clamp: auto
# balances first and clamps what that leaves (-008, -012).  A block
# wholly before the clamp point should be balanced, and is not: the
# count is not known while the container's content is laid out.
inclamp(b: ref Box): int
{
	for(p := b.parent; p != nil; p = p.parent) {
		if(p.kind == Kinline)
			continue;
		if(clampof(p) != 0)
			return clampof(p) > 0;
		if(isbfc(p))
			break;
	}
	return 0;
}

# line-clamp: auto's box and the content height its lines have,
# set while its lines are laid out
autoclampbox: ref Box;
autoclamph := -1;

# how many of b's lines line-clamp: auto keeps: those that end within
# its height or max-height (Overflow 4 §4.1); -1 for all when neither
# is definite
autoclamp(b: ref Box, a: array of ref Line): int
{
	if(b != autoclampbox || autoclamph < 0)
		return -1;
	n := 0;
	while(n < len a && a[n].y + a[n].h - b.bt - b.pt <= autoclamph)
		n++;
	if(n == len a)
		return -1;
	return n;
}

# the content height line-clamp: auto clamps b's lines to, -1 for none
autoclampavail(b: ref Box, sh, cbh: int): int
{
	h := sh;
	if(b.st.maxheight.kind != Style->Lnone) {
		mx := spech(b, b.st.maxheight, cbh);
		if(mx >= 0 && (h < 0 || mx < h))
			h = mx;
	}
	if(h < 0)
		return -1;
	mn := spech(b, b.st.minheight, cbh);
	if(mn > h)
		h = mn;	# a min-height over the max-height wins (line-clamp-auto-014)
	h -= vextra(b);
	if(h < 0)
		h = 0;
	return h;
}

# the lines line-clamp keeps, 0 for all: the property's, or the legacy
# -webkit-line-clamp's on a vertical -webkit-box
clampof(b: ref Box): int
{
	st := b.st;
	if(st.colcount > 0 || st.colwidth.kind != Style->Lauto)
		return 0;	# not a multicol container's (line-clamp-039)
	# not a form control's or a fieldset's lines (line-clamp-form-*)
	if(istag(b, Dom->Ttextarea) || istag(b, Dom->Tinput) || istag(b, Dom->Tselect) ||
	   istag(b, Dom->Tbutton) || istag(b, Dom->Tfieldset))
		return 0;
	if(st.clamp != 0 && (st.wbox & Style->WBclamp || (st.wbox & (Style->WBbox|Style->WBvert)) == (Style->WBbox|Style->WBvert)))
		return st.clamp;
	return 0;
}

# a block ellipsis (line-clamp's) follows the last place the line
# could have wrapped before it: what is after that goes, and with no
# such place, the characters cut to fit it, or all the line's text
# where it may not wrap (Overflow 4 §4.2, block-ellipsis-001, -013,
# -043; -044 and -045, tentative, would cut characters there too).
# kept is the line's fragments last first; x0 the line's start
wrapback(kept: list of ref Frag, x0, atsp, lim: int): (list of ref Frag, int, ref Frag)
{
	# the fragments as they are on the line
	a := array[len kept] of ref Frag;
	i := len a - 1;
	for(l := kept; l != nil; l = tl l)
		a[i--] = hd l;
	cut := -1;	# the fragment, and the character in it, the line ends before
	at := 0;
	nowrap := 0;	# text that may not wrap: with no opportunity in it, none of it stays
	for(i = len a - 1; i >= 0 && cut < 0; i--) {
		f := a[i];
		if(f.kind != Ftext || f.text == "")
			continue;
		ws := f.box.st.whitespace;
		if(ws == Style->Wpre || ws == Style->Wnowrap) {
			nowrap = 1;
			continue;
		}
		t := f.text;
		if(t == "\u00AD" && f.face != nil && f.x + ir(f.face.width(hyphenchar(f))) <= lim) {
			# a soft hyphen whose hyphen has room before the ellipsis:
			# the word breaks there (block-ellipsis-028)
			(cut, at) = (i, -1);
			break;
		}
		for(k := len t - 1; k >= 0; k--)
			if(t[k] == ' ' || t[k] == '\t' || hangsp(t[k])) {
				# the spaces before the opportunity go with it
				while(k > 0 && (t[k-1] == ' ' || t[k-1] == '\t' || hangsp(t[k-1])))
					k--;
				(cut, at) = (i, k);
				break;
			}
	}
	if(cut >= 0 && at == 0) {
		# the spaces in the fragments before it go with it too
		# (preserved spaces, a fragment each: block-ellipsis-032)
		for(j := cut - 1; j >= 0; j--) {
			f := a[j];
			if(f.kind == Fspan)
				continue;
			if(f.kind != Ftext || f.text == "" || !allspaces(f.text))
				break;
			cut = j;
		}
	}
	if(cut < 0 && !nowrap && atsp)
		cut = len a;	# it was cut at a space: all of it stays (block-ellipsis-030)
	else if(cut < 0 && !nowrap)
		(cut, at) = (0, 0);	# no opportunity: the whole line goes, whether the previous line wrapped or broke (block-ellipsis-016, -019, -021, -025)
	nk: list of ref Frag;
	end := x0;
	last: ref Frag;
	cutx := 1 << 30;	# where the line now ends: the inline boxes past it go, those across it end there (block-ellipsis-033)
	if(cut >= 0 && cut < len a) {
		cutx = a[cut].x;
		if(at < 0)
			cutx += ir(a[cut].face.width(hyphenchar(a[cut])));
		else if(at > 0)
			cutx += ir(a[cut].face.width(a[cut].text[0:at]));
	}
	for(i = 0; i < len a; i++) {
		f := a[i];
		if(f.kind == Fspan && cutx < (1 << 30) && i > cut) {
			if(f.x >= cutx && f.w > 0)
				continue;
			if(f.x + f.w > cutx)
				f.w = cutx - f.x;
		}
		if(f.kind == Ftext && f.text == "" && f.w == 0 && i > cut)
			continue;	# a <wbr> past the cut (block-ellipsis-015)
		if(f.kind == Ftext && f.text != "") {
			if(i > cut)
				continue;
			if(i == cut) {
				if(at == 0)
					continue;
				if(at < 0)
					f.text = hyphenchar(f);
				else
					f.text = f.text[0:at];
				f.fw = f.face.width(f.text);
				f.w = ir(f.fw);
			}
		} else if(f.kind == Fatomic && i > cut)
			continue;
		if(f.kind != Fspan && f.x + f.w > end) {
			end = f.x + f.w;
			last = nil;
			if(f.kind == Ftext && f.text != "")
				last = f;
		}
		nk = f :: nk;
	}
	return (nk, end, last);
}

# whose text-overflow b's lines take: an anonymous block's are its
# element's (text-overflow-in-anonymous-block)
# b is a textarea being edited: its text-overflow is clip, so that all
# of its value can be (Overflow 4 �3.2's "may", as Chromium and Gecko
# do; text-overflow-string-in-textarea-focused)
editing(b: ref Box): int
{
	if(layenv == nil || b.node <= 0 || b.node != layenv.focus)
		return 0;
	if(istag(b, Dom->Ttextarea))
		return 1;
	# an editing host with the caret: the same (text-overflow-ellipsis-editable-div-with-caret)
	d := curdoc;
	return d != nil && b.node < d.n && d.hasattr(b.node, "contenteditable") && lower(d.attr(b.node, "contenteditable")) != "false";
}

ellipsisbox(b: ref Box): ref Box
{
	while(b.node == 0 && b.parent != nil && !b.inl)
		b = b.parent;
	return b;
}

# the in-flow blocks of b's formatting context, in order, that count
# toward its line-clamp: not floats, not out of flow, not those that
# are formatting contexts of their own
clampable(c: ref Box): int
{
	return !isabs(c) && !c.inl && c.st.float == Style->Fnone && !clampwhole(c);
}

# a block line-clamp takes or cuts whole: a formatting context of its
# own, or one whose size its content does not give (contain: size;
# line-clamp-auto-046, -047)
clampwhole(c: ref Box): int
{
	return isbfc(c) || c.st.contain & Style->CTsize || istag(c, Dom->Tfieldset);	# (a fieldset is a formatting context of its own: webkit-line-clamp-027)
}

# line-clamp: auto's clamp points are after blocks as well as lines: a
# block that is a formatting context of its own is one, whole, with
# no ellipsis after it (Overflow 4 §4.1; line-clamp-auto-034)
clampblocks := 0;

# c is such a block, kept or cut whole
clampunit(c: ref Box): int
{
	return clampblocks && !isabs(c) && !c.inl && c.st.float == Style->Fnone && clampwhole(c);
}

# the lines in b's formatting context
clampcount(b: ref Box): int
{
	if(len b.lines > 0)
		return len b.lines;
	n := 0;
	for(i := 0; i < len b.kids; i++)
		if(clampable(b.kids[i]))
			n += clampcount(b.kids[i]);
		else if(clampunit(b.kids[i]))
			n++;
	return n;
}

# how many lines of b's formatting context end above lim, from b's
# top, with what closes the boxes they are in after them (close): the
# padding, border and margin of each (line-clamp-auto-021, -027)
clampfit(b: ref Box, lim, close, m: int): int
{
	if(len b.lines > 0) {
		n := 0;
		while(n < len b.lines && b.lines[n].y + b.lines[n].h + close + m <= lim)
			n++;
		return n;
	}
	n := 0;
	for(i := 0; i < len b.kids; i++) {
		c := b.kids[i];
		if(clampunit(c)) {
			if(c.y + c.h + mcollapse(c.mb, m) + close > lim)
				break;
			n++;
			continue;
		}
		if(!clampable(c))
			continue;
		# a block whose height is set, or held by a max-height, that
		# ends within the limit keeps all its lines, however far they
		# overflow it (line-clamp-auto-040, -043, -044)
		if(clampblocks && (c.st.height.kind != Style->Lauto || c.st.maxheight.kind != Style->Lnone) &&
		   c.y + c.h + mcollapse(c.mb, m) + close <= lim) {
			n += clampcount(c);
			continue;
		}
		# a clamp point inside a block whose height or min-height is set
		# leaves it that tall at least (line-clamp-auto-042)
		if(clampblocks && c.y + c.h + mcollapse(c.mb, m) + close > lim) {
			fl := spech(c, c.st.height, -1);
			if(fl < 0)
				fl = spech(c, c.st.minheight, -1);
			if(fl > 0 && c.y + fl + mcollapse(c.mb, m) + close > lim)
				break;
		}
		# its end margin collapses with what is pending where nothing
		# parts them (line-clamp-auto-030)
		k: int;
		if(c.pb + c.bb == 0 && !isbfc(c) && c.st.height.kind == Style->Lauto && c.st.minheight.kind == Style->Lauto)
			k = clampfit(c, lim - c.y, close, mcollapse(c.mb, m));
		else
			k = clampfit(c, lim - c.y, close + mcollapse(c.mb, m) + c.pb + c.bb, 0);
		n += k;
		if(k < clampcount(c))
			break;
	}
	return n;
}

# the nth line of b's formatting context ended with an ellipsis, and
# where b's content ends with it, from b's top; -1 if there are fewer,
# with how many are still to come.  What follows is discarded: the
# lines after it, and each box it is in ends there, its padding and
# border closing it (line-clamp-012)
clampkids(b: ref Box, n: int): (int, int, int)
{
	for(i := 0; i < len b.kids; i++) {
		c := b.kids[i];
		if(clampunit(c)) {
			if(--n > 0)
				continue;
			# the clamp point is after it: no ellipsis
			hideafter(b, i, c.mb == 0);
			return (0, c.y + c.h, c.mb);
		}
		if(!clampable(c))
			continue;
		y := -1;
		m := 0;
		whole := 0;
		if(len c.lines > 0) {
			if(len c.lines < n) {
				n -= len c.lines;
				continue;
			}
			whole = n == len c.lines;
			ln := c.lines[n-1];
			# (the clamp point at the block's end, an empty block
			# after it: no ellipsis, line-clamp-auto-032, -039; a
			# block that does not fit: one, line-clamp-balance-010)
			if(n < len c.lines || !emptynext(b, i)) {
				ellipsize(c, ln, ln.right, 1);
				bareellipsis(c, ln);
			}
			c.lines = c.lines[0:n];
			y = ln.y + ln.h;
		} else
			(n, y, m) = clampkids(c, n);
		if(y >= 0) {
			# a box with a height of its own, or held by a max-height,
			# keeps it (line-clamp-013, line-clamp-auto-044);
			# with none, it ends at the clamp point, the last child's
			# margin collapsing through its end where nothing parts
			# them (line-clamp-023, -025)
			if(c.st.height.kind == Style->Lauto && c.st.maxheight.kind == Style->Lnone) {
				if(c.pb + c.bb == 0 && !isbfc(c) && c.st.minheight.kind == Style->Lauto) {
					c.h = y;
					m = mcollapse(m, c.mb);
				} else {
					c.h = y + m + c.pb + c.bb;
					m = c.mb;
				}
			} else
				m = c.mb;
			# what follows in flow is not shown (line-clamp-with-abspos-004)
			hideafter(b, i, whole && c.mb == 0);
			return (0, c.y + c.h, m);
		}
	}
	return (n, -1, 0);
}

# something in flow that is not an empty block follows the last line
# of b's formatting context: line-clamp's count reached at that line
# clamps there (line-clamp-036)
hasafter(b: ref Box): int
{
	for(i := len b.kids - 1; i >= 0; i--) {
		k := b.kids[i];
		if(isabs(k) || k.st.float != Style->Fnone)
			continue;
		if(k.inl || !clampable(k))
			return 1;
		if(clampcount(k) > 0) {
			if(len k.lines > 0)
				return 0;
			return hasafter(k);
		}
		if(k.h > 0)
			return 1;
	}
	return 0;
}

# the next in flow after b's ith child is an empty block
emptynext(b: ref Box, i: int): int
{
	for(j := i+1; j < len b.kids; j++) {
		k := b.kids[j];
		if(isabs(k) || k.st.float != Style->Fnone)
			continue;
		# (one that is tall, or whose margins pass those before it,
		# does not fit: line-clamp-auto-048, -031)
		return !k.inl && !clampunit(k) && len k.lines == 0 && clampcount(k) == 0 && k.h == 0 &&
			mcollapse(k.mt, k.mb) <= b.kids[i].mb;
	}
	return 0;
}

# two adjoining margins collapsed (CSS 2.2 §8.3.1)
mcollapse(a, b: int): int
{
	if(a >= 0 && b >= 0)
		return max(a, b);
	if(a < 0 && b < 0)
		return min(a, b);
	return a + b;
}

# the floats in b's inline content placed below y, after line-clamp's
# last line, are not shown (line-clamp-with-floats-003)
clampfloats(b: ref Box, y: int)
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.st.float != Style->Fnone && !isabs(k)) {
			if(k.y >= y)
				clamphide(k);
		} else if(k.kind == Kinline)
			clampfloats(k, y);
	}
}

# hide what follows b's ith kid in flow, after the clamp point.  While
# fit, the clamp point is at that kid's end and empty blocks with no
# margins still fit before it, their positioned boxes shown
# (line-clamp-with-abspos-023; not after lines cut, -021, nor past a
# margin, line-clamp-auto-031)
hideafter(b: ref Box, i: int, fit: int)
{
	for(j := i+1; j < len b.kids; j++) {
		k := b.kids[j];
		if(isabs(k))
			continue;
		if(k.mt != 0 || k.mb != 0)
			fit = 0;
		if(fit)
			clamphideflow(k);
		else
			clamphide(k);
	}
}

# a block after line-clamp's last line: its content in flow is not
# drawn, but a positioned box in it with the block for its containing
# block is, where the block puts it (line-clamp-with-abspos-023)
clamphideflow(k: ref Box)
{
	if(k.inl || k.kind == Kinline || !hasabskid(k) || flowlines(k)) {
		clamphide(k);	# with lines of its own after the clamp, all of it goes (line-clamp-with-abspos-011)
		return;
	}
	k.h = 0;
	k.lines = nil;
	k.bl = k.br = k.bt = k.bb = 0;
	for(i := 0; i < len k.kids; i++)
		if(!isabs(k.kids[i]))
			clamphideflow(k.kids[i]);
}

# whether k or a box in its flow has lines
flowlines(k: ref Box): int
{
	if(k.lines != nil)
		return 1;
	for(i := 0; i < len k.kids; i++) {
		c := k.kids[i];
		if(!isabs(c) && flowlines(c))
			return 1;
	}
	return 0;
}

# a positioned box is laid out in k's flow, below it
hasabskid(k: ref Box): int
{
	for(i := 0; i < len k.kids; i++) {
		c := k.kids[i];
		if(isabs(c) || !c.inl && c.kind != Kinline && hasabskid(c))
			return 1;
	}
	return 0;
}

# k is after line-clamp's last line: nothing of it is drawn, as a
# collapsed column's cell is not
clamphide(k: ref Box)
{
	k.clip = 1;
	k.w = k.h = 0;
	k.bl = k.br = k.bt = k.bb = 0;
}

# s with its runs of white space and line separators as one blank, as
# text's are where white space collapses (text-overflow-string-010, -016,
# -018 to -023)
# a string shown alone, isolated in a paragraph of direction dir (0
# left to right, 1 right to left), in the order it is drawn: its
# right-to-left runs reversed and mirrored (an ellipsis string;
# line-clamp-with-text-overflow-string-004)
visualstr(s: string, dir: int): string
{
	if(bidi == nil || s == nil)
		return s;
	a := array[len s] of int;
	rtl := 0;
	for(i := 0; i < len s; i++) {
		a[i] = s[i];
		c := bidi->class(s[i]);
		if(c == Bidi->R || c == Bidi->AL || c == Bidi->AN)
			rtl = 1;
	}
	if(!rtl && dir == 0)
		return s;
	lv := bidi->levels(a, dir);
	o := bidi->reorder(lv);
	r := "";
	for(i = 0; i < len o; i++) {
		c := s[o[i]];
		if(lv[o[i]] % 2)
			c = bidi->mirror(c);
		r[len r] = c;
	}
	return r;
}

blanked(s: string): string
{
	r := "";
	sp := 0;
	for(i := 0; i < len s; i++) {
		case c := s[i] {
		' ' or '\t' or '\n' or '\r' or 16r0b or 16r0c or 16r85 or 16r2028 or 16r2029 =>
			if(!sp)
				r[len r] = ' ';
			sp = 1;
		* =>
			r[len r] = c;
			sp = 0;
		}
	}
	return r;
}

# a line that overflows its block's content edge at right, or one that
# must show more follows (force), ends with an ellipsis in the block's
# font: what does not fit before it is cut, a character at a time
# (UI 4 §5.2)
ellipsize(b: ref Box, ln: ref Line, right, force: int)
{
	rtl := b.st.dirrtl;
	if(b.st.unicodebidi == Style->UBplaintext) {
		# the line's own paragraph's direction: its lowest level, as
		# that paragraph's first strong character set it
		# (line-clamp-with-text-overflow-string-006)
		lo := -1;
		for(i := 0; i < len ln.frags; i++)
			if(ln.frags[i].kind == Ftext && ln.frags[i].text != nil && (lo < 0 || ln.frags[i].level < lo))
				lo = ln.frags[i].level;
		if(lo >= 0)
			rtl = lo % 2;
	}
	if(rtl) {
		# its end at the left, moved as right is from the line's
		# right: by where a script has scrolled it, negative here
		# (text-overflow-scroll-rtl-001)
		ellipsizertl(b, ln, b.bl + b.pl + (right - ln.right), force);
		return;
	}
	end := 0;
	endf: ref Frag;
	for(i := 0; i < len ln.frags; i++) {
		f := ln.frags[i];
		if(f.kind != Fspan && f.x + f.w > end) {
			end = f.x + f.w;
			endf = f;
		}
	}
	if(!force && end <= right)
		return;
	if(!force && b.st.hangpunct & 2 && endf != nil && endf.kind == Ftext && (t := endf.text) != nil &&
	   hangclose(t[len t - 1]) && end - ir(endf.face.width(t[len t - 1:])) <= right)
		return;	# a closing mark that ends it hangs past the edge: it fits (line-clamp-with-text-overflow-hanging-punctuation-001)
	if(force && b.st.bellipsis == nil)
		return;	# block-ellipsis: no-ellipsis (or ""): the line as it is (block-ellipsis-023, -024)
	if(!force && end > ln.cutend)
		ln.cutend = end;	# what it cuts can still be scrolled to (text-overflow-string-in-textarea-scrolled)
	# a block ellipsis goes after the text where it would be at the
	# line's start, and the line is aligned after (Overflow 4 §4.2;
	# webkit-line-clamp-051, -052)
	realign := force && (b.st.align == Style->Aright || b.st.align == Style->Aend || b.st.align == Style->Acenter);
	justify := force && b.st.align == Style->Ajustify && b.st.textjustify != 1;
	if(justify) {
		# the spaces justification widened back to their width (-053),
		# all of it moved back by as much as it moved it
		for(i = 0; i < len ln.frags; i++) {
			f := ln.frags[i];
			if(f.jx != 0) {
				a := real f.jx / real Jxunit;
				f.x -= ir(a);
				if(f.kind == Ftext)
					f.fx -= a - real ir(a);	# and the fraction (webkit-line-clamp-053)
			}
			f.jx = 0;
			if(f.kind == Ftext && f.text == " " && (nat := ir(f.fw)) < f.w)
				f.w = nat;
		}
	}
	if(realign) {
		# back to the start, unrounded: the alignment's fraction goes
		# with it (block-ellipsis-032)
		st0 := real right;
		for(i = 0; i < len ln.frags; i++) {
			f := ln.frags[i];
			fx := real f.x;
			if(f.kind == Ftext)
				fx += f.fx - f.wfx;
			if(f.kind != Fspan && fx < st0)
				st0 = fx;
		}
		if((a0 := st0 - real (b.bl + b.pl)) > 0.0)
			for(i = 0; i < len ln.frags; i++)
				fragby(ln.frags[i], -a0);
	}
	fc := face(b.st);
	e := "\u2026";
	if(!force && (eb := ellipsisbox(b)).st.ellipsistext != nil)
		e = blanked(eb.st.ellipsistext);	# (not text-overflow's string for line-clamp: line-clamp-with-text-overflow-string)
	else if(force)
		e = blanked(b.st.bellipsis);	# block-ellipsis
	e = visualstr(e, 0);
	ew := ir(fc.width(e));
	hw := 0.0;	# a closing mark ending it hangs past the end with hanging-punctuation: last (block-ellipsis-035)
	if(force && b.st.hangpunct & 2 && len e > 0 && hangclose(e[len e - 1]))
		hw = fc.width(e[len e - 1:]);
	lim := right - ir(fc.width(e) - hw);
	limr := real right - fc.width(e) + hw;	# (unrounded, and what passes it by less than half a pixel kept, as the box's width was rounded: "very long" and an ellipsis fill 10ch, line-clamp-text-overflow-001)
	kept: list of ref Frag;
	end = b.bl + b.pl;
	lx0 := end;	# where the line starts: past a float beside it (block-ellipsis-041)
	for(i = 0; i < len ln.frags; i++)
		if(i == 0 || ln.frags[i].x < lx0)
			lx0 = ln.frags[i].x;
	if(lx0 > end)
		end = lx0;
	else
		lx0 = end;
	first := !force;	# the line's first character or atomic is clipped, never elided (UI 4 §5.2); a block ellipsis displaces it (line-clamp-with-text-overflow-first-character-001)
	lastf: ref Frag;	# the text the ellipsis follows
	cutany := 0;	# made room for it
	cutsp := 0;	# the first character cut a space: what is kept ends where it could wrap
	for(i = 0; i < len ln.frags; i++) {
		f := ln.frags[i];
		case f.kind {
		Ftext =>
			if(f.text == "")
				break;
			if(f.fw > 0.0 && real f.x + f.fw > limr + 0.5 || f.fw <= 0.0 && f.x + f.w > lim) {
				t := f.text;
				k := len t;
				w := 0.0;
				if(f.level % 2) {
					# drawn reversed: its logical end is at the left, and
					# that is what is kept (text-overflow-027)
					j := 0;
					while(j < len t && real f.x + (w = f.face.width(t[j:])) > limr + 0.5)
						j++;
					if(j == len t && first && f.x <= lx0) {	# (the line's first character where it is drawn, at its left: not a run reversed at its right, line-clamp-with-text-overflow-bidi-001)
						j = len t - 1;
						w = f.face.width(t[j:]);
					}
					if(!cutany && j > 0 && j == len t && f.x > end && kept != nil)
						cutsp = 1;
					cutany = 1;
					if(j == len t)
						continue;
					f.text = t[j:];
					f.w = ir(w);
					f.fw = w;
					f.tls = 0;
					first = 0;
					if(f.x + f.w > end) {
						end = f.x + f.w;
						lastf = f;
					}
					kept = f :: kept;
					continue;
				}
				while(k > 0 && real f.x + (w = f.face.width(t[0:k])) > limr + 0.5)
					k--;
				if(k > 0 && k < len t && clusterext(t[k])) {
					# a grapheme cluster goes whole (text-overflow-012, -022)
					while(k > 0 && k < len t && clusterext(t[k]))
						k--;
					w = f.face.width(t[0:k]);
				}
				if(k == 0 && first) {
					k = 1;
					while(k < len t && clusterext(t[k]))
						k++;
					w = f.face.width(t[0:k]);
				}
				if(!cutany && (k < len t && (t[k] == ' ' || t[k] == '\t' || hangsp(t[k])) || k == 0 && f.x > end && kept != nil))
					cutsp = 1;	# cut where it could have wrapped: at a space, or the space before it (block-ellipsis-030)
				cutany = 1;
				if(k == 0)
					continue;
				f.text = t[0:k];
				f.w = ir(w);
				f.fw = w;
				f.tls = 0;
			}
			first = 0;
		Fatomic =>
			if(f.x + f.w > lim && !first) {
				cutany = 1;
				continue;
			}
			first = 0;
		Fspan =>
			if(f.x >= lim)
				continue;
			if(f.x + f.w > lim)
				f.w = lim - f.x;
		}
		if(f.kind != Fspan && !(f.kind == Ftext && f.text == "" && f.w == 0) && f.x + f.w > end) {
			end = f.x + f.w;
			lastf = nil;
			if(f.kind == Ftext && f.text != "")
				lastf = f;
		}
		kept = f :: kept;
	}
	if(force && cutany)
		(kept, end, lastf) = wrapback(kept, lx0, cutsp, lim);
	# after the end edges of the inline boxes the text ends (its
	# padding, border and margin), as the next content would be
	# (block-ellipsis-005)
	shift := 0;
	for(kl := kept; kl != nil && lastf != nil; kl = tl kl) {
		f := hd kl;
		if(f.kind == Fspan && f.last && inbox(lastf.box, f.box) && (d := f.x + f.w - end) > shift &&
		   d <= f.box.pr + f.box.br + f.box.mr && f.x + f.w <= lim)
			shift = d;
	}
	end += shift;
	(ey, base) := ellipsisy(b, ln, fc);
	ef := ref Frag(Ftext, end, ey, ew, ir(fc.ascent + fc.descent), base, b, e, fc, 0, 0, 0, 0, 0, 0, 0, 0.0, 0.0, fc.width(e), 0);
	if(force)
		ef.first = 2;	# line-clamp's block ellipsis: not of ::first-line
	if(lastf != nil) {
		# its glyphs go on from the text before it unrounded, as they
		# would in the same run
		ef.wfx = lastf.wfx;
		ef.fx = real (lastf.x + shift - end) + lastf.fx + lastf.fw;
	}
	kept = ef :: kept;
	a := array[len kept] of ref Frag;
	for(i = len a - 1; i >= 0; i--) {
		a[i] = hd kept;
		kept = tl kept;
	}
	ln.frags = a;
	if(justify && (free := right - (ef.x + ew)) > 0) {
		nsp := 0;
		for(i = 0; i < len a; i++)
			if(a[i].kind == Ftext && a[i].text == " " && a[i].w > 0 && a[i].x < ef.x)
				nsp++;
		if(nsp > 0) {
			# spread as justification spreads it, from the unrounded
			# end of the ellipsis (block-ellipsis-032)
			per := (real right - (real ef.x + ef.fx - ef.wfx + ef.fw)) / real nsp;
			if(per < 0.0)
				per = 0.0;
			acc := 0.0;
			for(i = 0; i < len a; i++) {
				f := a[i];
				sp := f.kind == Ftext && f.text == " " && f.w > 0 && f.x < ef.x;
				f.x += ir(acc);	# (as justification moves them: the glyphs to the fraction)
				if(f.kind == Ftext)
					f.fx += acc - real ir(acc);
				if(sp) {
					acc += per;
					f.w += ir(per);
				}
			}
		}
	}
	if(realign && (rfree := real right + ownfrac(b, b.w - hextra(b)) - (real ef.x + ef.fx - ef.wfx + ef.fw)) > 0.0) {	# (in the width given: finish's ownfrac)
		if(b.st.align == Style->Acenter)
			rfree /= 2.0;
		for(i = 0; i < len a; i++)
			fragby(a[i], rfree);	# unrounded, as alignment moves glyphs (block-ellipsis-032)
	}
}

# move a fragment along its line by d, its glyphs unrounded as
# alignment moves them
# text-group-align: the lines are aligned as a group as wide as the
# longest, placed in the content box by it, each line in the group by
# text-align (Text 4 §6.4)
groupalign(b: ref Box, a: array of ref Line, x0, cw: int)
{
	lo := array[len a] of real;
	hi := array[len a] of real;
	gw := 0.0;
	for(i := 0; i < len a; i++) {
		(lo[i], hi[i]) = (real (x0 + cw), real x0);
		for(j := 0; j < len a[i].frags; j++) {
			f := a[i].frags[j];
			if(f.w <= 0)
				continue;
			x := real f.x;
			if(f.kind != Fspan)
				x += f.fx - f.wfx;	# where it is, unrounded
			if(x < lo[i])
				lo[i] = x;
			if(x + fragw(f) > hi[i])
				hi[i] = x + fragw(f);
		}
		if(hi[i] - lo[i] > gw)
			gw = hi[i] - lo[i];
	}
	rtl := b.st.dirrtl;
	# where in a space of free pixels a thing goes by an alignment: none, half, all
	place := array[2] of real;
	for(k := 0; k < 2; k++) {
		al := b.st.tgalign - 1;
		if(k == 1)
			al = b.st.align;
		case al {
		Style->Aleft =>	place[k] = 0.0;
		Style->Aright =>	place[k] = 1.0;
		Style->Acenter =>	place[k] = 0.5;
		Style->Aend =>	place[k] = real (1 - rtl);
		* =>	place[k] = real rtl;
		}
	}
	# the group is a box of whole pixels, placed as auto margins place one
	gwi := int gw;
	if(real gwi < gw)
		gwi++;
	g := x0 + (cw - gwi) * int (2.0 * place[0]) / 2;
	for(i = 0; i < len a; i++) {
		if(hi[i] < lo[i])
			continue;
		e := gw - (hi[i] - lo[i]);	# (in the group's own width, as its text aligns)
		d := real g + b.pfx + e * place[1] - lo[i];	# (the box's own fraction kept)
		if(place[1] == 0.5)
			d -= 1.0/128.0;	# (as finish centres)
		for(j := 0; j < len a[i].frags; j++)
			fragby(a[i].frags[j], d);
	}
}

fragby(f: ref Frag, d: real)
{
	if(f.kind == Ftext) {
		r := real f.x + f.fx - f.wfx + d;
		f.x = ir(r);
		f.fx = f.wfx + r - real ir(r);
	} else
		f.x += ir(d);
}

# ellipsize in a right-to-left block: the line's end is at its left
# (left, the content edge), and what passes it is cut there, the
# ellipsis before it (text-overflow-ellipsis-rtl-001)
ellipsizertl(b: ref Box, ln: ref Line, left, force: int)
{
	start := 16r7fffffff;
	for(i := 0; i < len ln.frags; i++) {
		f := ln.frags[i];
		if(f.kind != Fspan && f.x < start)
			start = f.x;
	}
	if(!force && (start == 16r7fffffff || start >= left) || force && b.st.bellipsis == nil)
		return;	# (forced on a line with nothing on it, a <br>'s: the ellipsis alone, at its right, as ellipsize's at its left: line-clamp-empty-line-001)
	if(!force && (ln.cutend == 0 || start < ln.cutend))
		ln.cutend = start;	# what it cuts can still be scrolled to, as ellipsize keeps its end (text-overflow-scroll-rtl-001)
	fc := face(b.st);
	e := "\u2026";
	if(!force && (eb := ellipsisbox(b)).st.ellipsistext != nil)
		e = blanked(eb.st.ellipsistext);
	else if(force)
		e = blanked(b.st.bellipsis);
	e = visualstr(e, 1);
	ew := ir(fc.width(e));
	lim := left + ew;
	liml := real left + fc.width(e) - 0.5;	# (unrounded, and what passes it by less than half a pixel kept, as ellipsize's limr)
	kept: list of ref Frag;
	start = 16r7fffffff;
	first := !force;	# the line's first character, at its right, is clipped, never elided (a block ellipsis displaces it)
	# from the right, by where each is (the fragments are in logical
	# order where an embedded run is: text-overflow-011)
	ord := array[len ln.frags] of int;
	for(i = 0; i < len ord; i++) {
		j := i;
		for(; j > 0 && ln.frags[ord[j-1]].x > ln.frags[i].x; j--)
			ord[j] = ord[j-1];
		ord[j] = i;
	}
	for(oi := len ord - 1; oi >= 0; oi--) {
		f := ln.frags[ord[oi]];
		case f.kind {
		Ftext =>
			if(f.text == "")
				break;
			if(f.x < lim) {
				t := f.text;
				r := f.x + f.w;
				w := 0.0;
				if(f.level % 2) {
					# drawn reversed: its logical end is at the left
					k := len t;
					while(k > 0 && real r - (w = f.face.width(t[0:k])) < liml)
						k--;
					if(k == 0 && first) {
						k = 1;
						w = f.face.width(t[0:1]);
					}
					if(k == 0)
						continue;
					t = t[0:k];
				} else {
					j := 0;
					while(j < len t && real r - (w = f.face.width(t[j:])) < liml)
						j++;
					if(j == len t && first) {
						j = len t - 1;
						w = f.face.width(t[j:]);
					}
					if(j == len t)
						continue;
					t = t[j:];
				}
				f.text = t;
				f.w = ir(w);
				f.fw = w;
				f.x = r - f.w;
				f.tls = 0;
			}
			first = 0;
		Fatomic =>
			if(f.x < lim && !first)
				continue;
			first = 0;
		Fspan =>
			if(f.x + f.w <= lim)
				continue;
			if(f.x < lim) {
				f.w = f.x + f.w - lim;
				f.x = lim;
			}
		}
		if(f.kind != Fspan && f.x < start)
			start = f.x;
		kept = f :: kept;
	}
	if(start == 16r7fffffff && force)
		start = ln.right;	# nothing kept: from the start edge, the right (line-clamp-with-text-overflow-first-line-001)
	else if(start == 16r7fffffff)
		start = lim;
	(ey, base) := ellipsisy(b, ln, fc);
	ef := ref Frag(Ftext, start - ew, ey, ew, ir(fc.ascent + fc.descent), base, b, e, fc, 0, 0, 0, 0, 0, 0, 0, 0.0, 0.0, real ew, 0);
	if(force)
		ef.first = 2;	# line-clamp's block ellipsis: not of ::first-line
	a := array[len kept + 1] of ref Frag;
	a[0] = ef;
	for(i = 1; i < len a; i++) {
		a[i] = hd kept;
		kept = tl kept;
	}
	ln.frags = a;
}

dbgline := 0;
linefrac := 0.0;	# how far below the line's y its true top is: its baseline is the true one, rounded
finishh := -1.0;	# the height finish gave its line, unrounded; -1 where it is no sum of text's

endline(f: ref Ifc, ln: ref Ln, x0, first, forced: int): ref Line
{
	if(balancecount != nil && balancegroup < len balancecount)
		balancecount[balancegroup]++;
	linefrac = f.frac;
	line := finish(f.l, f.b, ln, f.y, x0, first, forced);
	linefrac = 0.0;
	if(ln.brk)
		brklines = line :: brklines;
	# a line's height in fractions of a pixel (16px text at 1.6 is
	# 25.6): the next line goes where they add up to, rounded, as
	# Chromium keeps the fraction to 1/64 px; rounded a line at a time,
	# seven lines were 182px where Chromium's are 179, and a long page
	# drifted down a line in each few screens (Python's documentation)
	if(finishh >= 0.0) {
		end := real f.y + f.frac + finishh;
		ny := ir(end);
		if(ny > f.y) {
			line.h = ny - f.y;
			f.frac = end - real ny;
		} else
			f.frac = 0.0;
	}	# (a line of no text's fractions is whole pixels: the fraction it came in with stays)
	f.y += line.h;
	for(bl := ln.below; bl != nil; bl = tl bl)
		(hd bl).sy = f.y;
	placepending(f, ln);
	return line;
}

collapsible(st: ref St): int
{
	ws := st.whitespace;
	return ws == Style->Wnormal || ws == Style->Wnowrap || ws == Style->Wpreline;
}

# hanging-punctuation: allow-end, force-end.  Does the word at the
# head of il fit the line once the stop or comma ending it hangs past
# the end edge?  Only the one mark hangs, and only when it is what
# overflows (hanging-punctuation-allow-end-basic).
endhangs(ln: ref Ln, il: list of ref Item): int
{
	it := hd il;
	if(len it.text < 2 || it.face == nil)
		return 0;
	c := it.text[len it.text - 1];
	# text-spacing-trim's normal: fullwidth closing punctuation is set
	# half-width at a line's end where it does not otherwise fit
	# (Text 4 §8.4; text-spacing-trim-end-001, -end-span-001)
	trim := fwclose(c);
	if(!trim && (!(it.box.st.hangpunct & 12) || !hangstop(c)))
		return 0;
	# the line must be able to break after it: not into a word or an
	# atomic box glued to it (a nowrap span: hanging-punctuation-allow-end)
	for(nl := tl il; nl != nil; nl = tl nl) {
		x := hd nl;
		case x.kind {
		Iopen or Iclose or Ifloat or Iabs =>
			continue;
		Iword =>
			if(!wordgap(it.box, it.text, x, 0))
				return 0;
		Iatomic =>
			if(nowrapbetween(it.box, x.box))
				return 0;
		}
		break;
	}
	hw := it.face.width(it.text[len it.text - 1:]);
	if(trim && !(it.box.st.hangpunct & 12 && hangstop(c)))
		hw /= 2.0;
	return ln.x + segwidth(il) - hw <= cutavail(ln) + 0.5;
}

# fullwidth closing punctuation, which text-spacing-trim may set half-width
fwclose(c: int): int
{
	case c {
	16r3009 or 16r300B or 16r300D or 16r300F or 16r3011 or
	16r3015 or 16r3017 or 16r3019 or 16r301B or 16rFF09 or 16rFF3D or 16rFF5D or 16rFF60 =>
		return 1;
	}
	return 0;
}

# the stops and commas that may hang at a line's end (Text 4 §8.2)
hangstop(c: int): int
{
	case c {
	',' or '.' or 16r60C or 16r6D4 or 16r3001 or 16r3002 or 16rFF0C or 16rFF0E or 16rFE50 or 16rFE51 or 16rFE52 or 16rFF61 or 16rFF64 =>
		return 1;
	}
	return 0;
}

# May the line break before the word it?  Not between two words with
# nothing between them (a float or an absolute does not come between:
# white-space-processing-048), unless the characters at the join give
# an opportunity (UAX #14), and never into nowrap text.
canbreak(ln: ref Ln, it: ref Item): int
{
	for(fl := ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(f.kind == Fspan || f.kind == Ftext && f.box != nil && f.box.kind != Ktext)
			continue;	# inline box edges, the marks of absolutes, an outside marker
		if(f.kind == Fatomic) {
			# after an atomic inline, as after a contingent break (UAX
			# #14 LB20; line-breaking-atomic-002, -009), unless what
			# follows attaches to it or glues: a mark, a joiner, a word
			# joiner, a glue character other than a no-break space
			if(len it.text == 0 || it.text[0] == 16rA0 || bidi == nil)
				return 1;
			case bidi->lbclass(it.text[0]) {
			Bidi->LBCM or Bidi->LBZWJ or Bidi->LBWJ or Bidi->LBGL =>
				return 0;
			}
			return 1;
		}
		if(f.kind == Ftext && f.text == "\u00AD")	# a soft hyphen: if its hyphen has room, or nothing else on the line could break (shy-styling-001)
			return f.face == nil || ln.x + f.face.width(hyphenchar(f)) <= real ln.avail + 0.5 || !earlierbreak(ln, f);
		if(f.kind != Ftext || f.text == "" || f.text == " " || isblankrun(f.text) || hangsep(f.text))
			return 1;	# a space, a zero-width one
		return wordgap(f.box, f.text, it, 0);
	}
	return 0;	# nothing but inline box edges before it: no opportunity (a padded link's text went under its padding)
}

# Do the letters either side of the soft hyphen at i-1 join (Arabic
# and the like)?  Then it stays inside the word, for shaping's sake,
# and no line breaks there (hyphens-shaping-001).
joinedacross(s: string, i, st0: int): int
{
	if(bidi == nil || i >= len s)
		return 0;
	p := i - 2;
	while(p >= st0 && bidi->joining(s[p]) == Bidi->JT)
		p--;
	if(p < st0)
		return 0;
	jp := bidi->joining(s[p]);
	jn := bidi->joining(s[i]);
	return jp != Bidi->JU && jp != Bidi->JT && jn != Bidi->JU && jn != Bidi->JT;
}

# A soft hyphen at the end of a line shows the hyphenate character
# (Text 4 §5.4; hyphens-manual-011).
hyphenate(ln: ref Ln)
{
	for(fl := ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(f.kind == Fspan || f.kind == Ftext && f.text == "")
			continue;	# (an out-of-flow box's mark: hyphens-out-of-flow-002)
		if(f.kind == Ftext && f.text == "\u00AD" && f.face != nil) {
			f.text = hyphenchar(f);
			f.fw = f.face.width(f.text);
			f.w = ir(f.fw);
			ln.x += f.fw;
		}
		return;
	}
}

# the hyphenate character as drawn at the soft hyphen fragment f:
# the hyphen (U+2010) only where the font has it, else hyphen-minus
hyphenchar(f: ref Frag): string
{
	t := f.box.st.hyphenchar;
	if(t == "\u2010" && f.face != nil && !f.face.has(16r2010))
		t = "-";
	return t;
}

# is there a break opportunity on the line already (a space, an
# ideographic one, a zero-width one), before the fragment g?
earlierbreak(ln: ref Ln, g: ref Frag): int
{
	for(fl := ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(f == g || f.kind != Ftext)
			continue;
		if(f.text == " " || f.text == "" || hangsep(f.text) || f.text == "\u00AD")
			return 1;
	}
	return 0;
}

# Is the item preceded on the line by a collapsible space whose boundary
# with it is outside nowrap text?  A word of a nowrap box may then start
# a line after it, as the opportunity is the space's (white-space-007).
spacebefore(ln: ref Ln, it: ref Item): int
{
	for(fl := ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(f.kind == Fspan || f.kind == Ftext && f.box != nil && f.box.kind != Ktext)
			continue;
		if(f.kind != Ftext || f.text != " " && !hangsep(f.text))
			return 0;
		# an opportunity outside nowrap text, as one collapsed into
		# the space may be (white-space-007); or the space's own,
		# by its own white-space (Text 3 §5.1: a space's
		# opportunity is its box's, not the common ancestor's;
		# white-space-wrap-after-nowrap-001)
		if(!nowrapbetween(f.box, it.box) || ln.spwrap)
			return 1;
		ws := f.box.st.whitespace;
		return ws != Style->Wnowrap && ws != Style->Wpre;
	}
	return 0;
}

# Is the item a nowrap word that follows a word of wrapping text on
# the line, the boundary between them outside nowrap text?  Then the
# characters at the join decide, as between any two texts: word-break:
# break-all breaks there (break-boundary-2-chars-001).
wordbefore(ln: ref Ln, it: ref Item): int
{
	for(fl := ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(f.kind == Fspan || f.kind == Ftext && f.box != nil && f.box.kind != Ktext)
			continue;
		if(f.kind == Fatomic && f.box != nil)
			return !nowrapbetween(f.box, it.box);	# an atomic inline in a nowrap box of its own (line-breaking-032)
		if(f.kind != Ftext || f.box == nil || f.box == it.box || f.text == "" || f.text == "\u00AD" || isblankrun(f.text) || hangsep(f.text))
			return 0;
		return !nowrapbetween(f.box, it.box);	# the nearest common ancestor's white-space decides (Text 3 §5; line-breaking-ic-003)
	}
	return 0;
}

# May the line break before an atomic inline?  It breaks like an
# ideograph: not after a glue character such as a no-break space, nor
# after an opening one (Text 3 §5.1, UAX #14).
atomicbreak(ln: ref Ln, k: ref Box): int
{
	for(fl := ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(f.kind == Fspan || f.kind == Ftext && f.box != nil && f.box.kind != Ktext)
			continue;
		if(f.box != nil && nowrapbetween(f.box, k))
			return 0;	# nowrap holds even beside a space or another atomic inline
		if(f.kind != Ftext || f.text == "" || f.text == "\u00AD" || f.text == " " || isblankrun(f.text) || hangsep(f.text))
			return 1;
		c := f.text[len f.text - 1];
		if(bidi != nil && bidi->lbclass(c) == Bidi->LBCM)
			return 0;	# a combining mark holds what follows to its base (line-breaking-atomic-016)
		if(c == 16rA0)
			return 1;	# a no-break space beside an atomic inline breaks, as browsers have it (line-breaking-atomic-001)
		if(bidi == nil)
			return 1;
		case bidi->lbclass(c) {
		Bidi->LBGL or Bidi->LBWJ or Bidi->LBZWJ or Bidi->LBOP or Bidi->LBBB or Bidi->LBQU =>
			return 0;	# glue, joiners, openers and quotes hold it (UAX #14 LB12, LB14, LB19)
		}
		return 1;
	}
	return 0;	# nothing but inline box edges before it: no opportunity, as for text (text-indent-overflow's reference)
}

# Is the boundary between the boxes a and b inside nowrap or pre text?
# The white-space of their nearest common ancestor decides (Text 3
# §4.1.1), not either box's own.
nowrapbetween(a, b: ref Box): int
{
	for(p := a; p != nil; p = p.parent)
		for(q := b; q != nil; q = q.parent)
			if(p == q)
				return p.st.whitespace == Style->Wnowrap || p.st.whitespace == Style->Wpre;
	return 0;
}

# May a line break between the word ptext of the text box pbox and the
# word it, with nothing between them?  Words of one text were split
# where it may (text()); between texts the characters at the join
# decide (UAX #14), unless either text is nowrap.  overflow-wrap breaks
# anywhere when a sequence fails to fit, which is when a line asks
# (min 0); for the min-content size (min 1) only overflow-wrap:
# anywhere and word-break: break-word count (Text 4 §5.5).
wordgap(pbox: ref Box, ptext: string, it: ref Item, min: int): int
{
	if(pbox == it.box)
		return 1;
	if(len ptext == 0 || len it.text == 0)
		return 1;
	if(nowrapbetween(pbox, it.box))
		return 0;
	if(it.box.st.breakall == 2 || pbox.st.breakall == 2)
		return 1;	# line-break: anywhere
	if(min && (it.box.st.anywhere == 2 || pbox.st.anywhere == 2))
		return 1;	# (in a line, overflow-wrap breaks only where the line has no other: layitems)
	lbmode = it.box.st.lbmode;
	lbcjk = cjklang(langof(it.box.node));
	lbbreakall = it.box.st.breakall == 1 || pbox.st.breakall == 1;
	lbkeepall = ((it.box.st.keepall | pbox.st.keepall) & 1) != 0;
	r := lbbreak(ptext[len ptext - 1], it.text[0]);
	lbbreakall = 0;
	lbkeepall = 0;
	return r;
}

# a word kept whole by keep-all that normal breaking would split
keptall(it: ref Item): int
{
	if((it.box.st.keepall & 1) == 0 || bidi == nil)
		return 0;
	for(i := 1; i < len it.text; i++)
		if(cjkletter(bidi->lbclass(it.text[i-1])) && cjkletter(bidi->lbclass(it.text[i])))
			return 1;
	return 0;
}

# an ideographic or full-width comma or full stop
cjkstop(c: int): int
{
	return c == 16r3001 || c == 16r3002 || c == 16rFF0C || c == 16rFF0E || c == 16rFF61 || c == 16rFF64;
}

# the classes no break comes before
lbnever(c: int): int
{
	case c {
	Bidi->LBCL or Bidi->LBCP or Bidi->LBIS or Bidi->LBSY or Bidi->LBEX or Bidi->LBNS or
	Bidi->LBHY or Bidi->LBCM or Bidi->LBZWJ or Bidi->LBIN or Bidi->LBWJ or Bidi->LBGL or Bidi->LBQU =>
		return 1;
	}
	return 0;
}

# whether the text after a word offers a break of its own: keep-all
# is relaxed only where it leaves none (overflow-wrap-normal-keep-all-001),
# not for a phrase too wide that ends in one (word-break-keep-all-001)
laterbreak(il: list of ref Item): int
{
	for(; il != nil; il = tl il)
		case (hd il).kind {
		Iword or Ispace or Ibreak or Iatomic =>
			return 1;
		}
	return 0;
}

# a letter of Chinese, Japanese or Korean, by line-break class
cjkletter(c: int): int
{
	case c {
	Bidi->LBID or Bidi->LBCJ or Bidi->LBH2 or Bidi->LBH3 or Bidi->LBJL or Bidi->LBJV or Bidi->LBJT =>
		return 1;
	}
	return 0;
}

# is the language Chinese or Japanese? (the 〜 rule of Text 4 §5.3)
# by its writing system: a script subtag says which, over the
# language's own (writing-system-line-break-001: ja-Hang is Korean;
# writing-system-segment-break-001: ain-Kana is Japanese)
cjklang(l: string): int
{
	(lg, sc) := ("", "");
	for(i := 0; i <= len l; i++)
		if(i == len l || l[i] == '-') {
			lg = lowstr(l[0:i]);
			if(i + 5 <= len l && (i + 5 == len l || l[i+5] == '-'))
				sc = lowstr(l[i+1:i+5]);
			break;
		}
	if(sc != nil && sc[0] >= 'a' && sc[0] <= 'z')
		case sc {
		"hani" or "hans" or "hant" or "kana" or "hira" or "hrkt" or "jpan" or "yiii" =>
			return 1;
		* =>
			return 0;
		}
	return lg == "ja" || lg == "zh" || lg == "yi";
}

lowstr(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s;
}

# The width of the unbreakable run of items starting at the word at the
# head of il: words with no opportunity between them, the edges of
# inline boxes among them (a float or an absolute takes no room).  It
# reaches to the farthest right edge: a negative margin at its end
# does not pull the glyphs before it back in.
# Inside nowrap text, what follows a float up to the next opportunity
# is on this line whatever happens: the float has room beside it only
# if that fits too (float-nowrap-9: the float goes after the line).
gluedafter(il: list of ref Item): real
{
	for(l := il; l != nil; l = tl l)
		case (hd l).kind {
		Iword or Ispace =>
			if((hd l).nowrap)
				return segwidth(il);
			return 0.0;
		Iopen or Iclose =>
			;
		* =>
			return 0.0;
		}
	return 0.0;
}

# wrap-inside: avoid (Text 4): a break inside more such boxes than
# another is taken only where the other is not; segwidth, measuring
# what follows a break of segavoid's depth, runs on past those deeper
segavoid := -1;

# the inline boxes of wrap-inside: avoid around b, up to its block
avoiddepth(b: ref Box): int
{
	n := 0;
	if(b != nil && b.kind == Ktext)
		b = b.parent;
	for(; b != nil && b.kind == Kinline; b = b.parent)
		n += b.st.wrapavoid;
	return n;
}

# whether the text the line ends with may break anywhere
anywherebefore(ln: ref Ln): int
{
	for(fl := ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(f.kind == Fspan || f.kind == Ftext && f.box != nil && f.box.kind != Ktext)
			continue;
		return f.kind == Ftext && f.box != nil && f.box.st.anywhere != 0;
	}
	return 0;
}

# the depth of the break before it, after what is on the line
brkdepth(ln: ref Ln, it: ref Item): int
{
	d := avoiddepth(it.box);
	for(fl := ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(f.kind == Fspan || f.kind == Ftext && f.box != nil && f.box.kind != Ktext)
			continue;
		if(f.box != nil)
			d = min(d, avoiddepth(f.box));
		break;
	}
	return d;
}

segx0 := -1.0;	# where the segment segwidth measures starts on its line, if known

segwidth(il: list of ref Item): real
{
	w := 0.0;
	pos := 0.0;
	trail := 0.0;	# the letter spacing after the segment's last character: trimmed if the line ends there
	tailneg := 0.0;	# negative inline box edges after the last word: they pull the segment's end back
	prev: ref Item;
	for(; il != nil; il = tl il) {
		x := hd il;
		case x.kind {
		Iword =>
			if(prev != nil && wordgap(prev.box, prev.text, x, 0) && (segavoid < 0 || min(avoiddepth(prev.box), avoiddepth(x.box)) <= segavoid))
				return segend(w, pos, trail, tailneg);
			if(x.hang == 2) {
				prev = x;	# a closing mark that hangs at the end: not part of what must fit (hanging-punctuation-inline-001)
				continue;
			}
			pos += x.w;
			trail = x.tls;
			tailneg = 0.0;
			prev = x;
		Iopen or Iclose =>
			pos += x.w;
			if(x.w > 0.0)
				trail = 0.0;
			else
				tailneg += x.w;
		Ifloat or Iabs =>
			;
		Ispace =>
			if(!x.nowrap && (segavoid < 0 || avoiddepth(x.box) <= segavoid))
				return segend(w, pos, trail, tailneg);
			# a space in nowrap text is no opportunity, nor one inside
			# more boxes of wrap-inside: avoid than the break before
			# the segment is: the segment
			# runs on to the next one ("Eva Marie Saint" whole)
			tw := x.w;
			if(x.text == "\t" && segx0 >= 0.0 && tw > 0.0) {
				# a preserved tab goes to the next stop from where it is
				# (block-ellipsis-033)
				tw = tabwat(segx0 + pos, x);
			}
			pos += tw;
			trail = 0.0;
			prev = nil;
		* =>
			return segend(w, pos, trail, tailneg);
		}
		if(pos > w)
			w = pos;
	}
	return segend(w, pos, trail, tailneg);
}

# the width a segment needs: its furthest extent (a negative margin
# closing it does not pull a word back into the line: browsers fit the
# word before its box's end edge, firefox-bug-1881495), less the
# letter spacing after its last character
segend(w, pos, trail, nil: real): real
{
	if(pos >= w)
		return pos - trail;
	return w;
}

removebox(l: list of ref Box, b: ref Box): list of ref Box
{
	r: list of ref Box;
	for(; l != nil; l = tl l)
		if(hd l != b)
			r = hd l :: r;
	o: list of ref Box;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

newline(f: ref Ifc, old: ref Ln, opened: list of ref Box): ref Ln
{
	return newline1(f, old, opened, 0);
}

# forced: the line follows a forced break, which each-line indents as
# a first line (and each-line hanging leaves as one)
newline1(f: ref Ifc, old: ref Ln, opened: list of ref Box, forced: int): ref Ln
{
	ln := ref Ln(old.para, nil, 0.0, f.cw, 0, 0, nil, 0.0, nil, nil, 0, Nostart, 0.0, 0, 0);
	ie := f.b.st.indenteach;
	if(forced && ie & 1) {
		if(!(ie & 2))
			ln.indent = real res(f.b.st.indent, f.cw);
	} else if(ie & 2)
		ln.indent = real res(f.b.st.indent, f.cw);	# hanging: every line after the first
	linestart(f, ln);
	# inline boxes still open continue on the new line
	r: list of ref Box;
	for(l := opened; l != nil; l = tl l)
		r = hd l :: r;
	for(; r != nil; r = tl r)
		ln.open = (hd r, ln.x, 0, -1) :: ln.open;
	return ln;
}

splitword(it: ref Item, avail: real): (ref Item, ref Item)
{
	s := it.text;
	w := 0.0;
	k := 0;
	while(k < len s) {
		ke := clusterend(s, k);	# (whole grapheme clusters)
		if(ke >= len s)
			break;
		cw := it.face.width(s[k:ke]);
		if(joinsat(s, ke) || k > 0 && joinsat(s, k))
			cw = it.face.width(s[0:ke] + joinmark(s, ke)) - w;	# (in the forms they join in)
		if(w + cw > avail && k > 0)
			break;
		w += cw;
		k = ke;
	}
	if(k == 0)
		k = clusterend(s, 0);
	if(k >= len s)
		return (nil, nil);
	# letters that join either side of the break keep their joining
	# forms (overflow-wrap-shaping-001)
	zj := joinmark(s, k);
	h := ref *it;
	h.text = s[0:k] + zj;
	h.w = it.face.width(h.text);
	t := ref *it;
	t.text = zj + s[k:];
	t.w = it.face.width(t.text);
	return (h, t);
}

# do the letters either side of s[k] join (Arabic and the like)?
joinsat(s: string, k: int): int
{
	if(bidi == nil || k <= 0 || k >= len s)
		return 0;
	p := k - 1;
	while(p > 0 && bidi->joining(s[p]) == Bidi->JT)
		p--;
	jp := bidi->joining(s[p]);
	jn := bidi->joining(s[k]);
	return (jp == Bidi->JD || jp == Bidi->JL || jp == Bidi->JC) && (jn == Bidi->JD || jn == Bidi->JR || jn == Bidi->JC);
}

joinmark(s: string, k: int): string
{
	if(joinsat(s, k))
		return "\u200D";
	return "";
}

# is k inside b (b itself counts)?
inbox(k, b: ref Box): int
{
	for(; k != nil; k = k.parent)
		if(k == b)
			return 1;
	return 0;
}

removefrag(l: list of ref Frag, f: ref Frag): list of ref Frag
{
	r, o: list of ref Frag;
	for(; l != nil; l = tl l)
		if(hd l != f)
			r = hd l :: r;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

# a space's width on the line: a tab's is to the next tab stop, a
# multiple of the tab size from the content edge (CSS Text 3 §4.1); a
# tab at a stop is a whole one
tabw(ln: ref Ln, it: ref Item): real
{
	return tabwat(ln.x, it);
}

tabwat(lx: real, it: ref Item): real
{
	w := it.w;
	if(it.text == "\t" && w > 0.0) {
		m := math->fmod(lx, w);
		if(m < 0.0)
			m += w;	# left of the content edge (a negative text-indent): the stops go on there (text-indent-tab-positions-001)
		w -= m;
		# closer to the next stop than 0.5ch: the one after (CSS Text 3
		# §4.2; tab-stop-threshold-002, -007)
		if(it.face != nil) {
			th := it.face.width("0")/2.0;
			if(w < th)
				w += it.w * math->ceil((th - w) / it.w);
		}
	}
	return w;
}

# A line's glyphs are one run from where the line begins: each is
# placed by its own position from there, unrounded, and rounded once
# (fonts' drawat), as Chromium keeps the fraction to 1/64 px and snaps
# only when painting.  A fragment's x is its start rounded; fx-wfx is
# how far its glyphs go past that.  So text cut by a float, an inline
# box or a no-break space is drawn as it would be uncut, and text in
# a box (an inline-block, a cell, a float) where the line's would be
# (paintfx, Box.pfx).
textfrag(ln: ref Ln, it: ref Item): ref Frag
{
	runstart(ln);
	return ref Frag(Ftext, ir(ln.x), 0, ir(it.w), 0, 0, it.box, it.text, it.face, 0, 0, it.deco, it.decocolor, it.level, ir(it.tls), it.hang,
		ln.x - real ir(ln.x), ln.wstart - real ir(ln.wstart), it.w, 0);
}

# the line's run begins with what is placed first on it: from the
# line's left edge unrounded (past a float, bandfrac)
runstart(ln: ref Ln)
{
	if(ln.wstart > Nostart)
		return;
	ln.wstart = ln.x;
	if(!ln.content)
		ln.wstart -= ln.phase;
}

# The inline boxes opened at the end of a line with nothing of theirs
# on it yet, outermost first, each with the width of its start edge:
# taken off the line, which ends where the first of them began.  The
# line breaks before them, so their start edges go to the next line
# with their content (inline-box-border-line-break).
takeopens(ln: ref Ln): list of (ref Box, real, int)
{
	r: list of (ref Box, real, int);
	x := ln.x;
	l := ln.open;
	for(; l != nil; l = tl l) {
		(ob, ox, ofirst, olevel) := hd l;
		if(!ofirst || hasfrag(ln, ob))
			break;
		if(x - ox <= 0.0 && ob.ml + ob.bl + ob.pl <= 0 && hasabsmark(ln, ob))
			break;	# no start edge and an absolute's place in it: its first fragment is here (position-absolute-in-inline-004)
		r = (ob, x - ox, olevel) :: r;
		x = ox;
	}
	if(r == nil)
		return nil;
	# (a box with no start edge goes too: it begins after the break, and
	# its line height is the next line's, not this one's; block-ellipsis-036)
	some := 0;
	for(fl := ln.frags; fl != nil && !some; fl = tl fl)
		some = (hd fl).kind == Fatomic || (hd fl).kind == Ftext && (hd fl).text != nil && !isblankrun((hd fl).text);
	if(!some)
		return nil;	# nothing else on the line: they stay, and their content overflows
	ln.open = l;
	ln.x = x;
	# the static places of absolutely positioned boxes in them go
	# with them (line-breaking-018)
	keep: list of ref Frag;
	for(fl = ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(isabsmark(f) && f.x >= ir(x) && inmoved(f.box, r))
			movedmarks = f :: movedmarks;
		else if(isabsmark(f) && f.x >= ir(x))
			movedbefore = f :: movedbefore;	# between the break and the boxes: before them on the next line (line-breaking-019)
		else
			keep = f :: keep;
	}
	if(movedmarks != nil || movedbefore != nil)
		for(ln.frags = nil; keep != nil; keep = tl keep)
			ln.frags = hd keep :: ln.frags;
	return r;
}

# the marks of absolutely positioned boxes takeopens took from the line
movedmarks: list of ref Frag;
movedbefore: list of ref Frag;	# (those outside the boxes it took)

inmoved(b: ref Box, r: list of (ref Box, real, int)): int
{
	for(; r != nil; r = tl r) {
		(ob, nil, nil) := hd r;
		if(inbox(b, ob))
			return 1;
	}
	return 0;
}

# the fragment of no width marking an absolutely positioned box's static place
isabsmark(f: ref Frag): int
{
	return f.kind == Ftext && f.w == 0 && f.text == "" && f.box != nil && isabs(f.box);
}

hasabsmark(ln: ref Ln, b: ref Box): int
{
	for(fl := ln.frags; fl != nil; fl = tl fl)
		if(isabsmark(hd fl) && inbox((hd fl).box, b))
			return 1;
	return 0;
}

hasfrag(ln: ref Ln, b: ref Box): int
{
	for(fl := ln.frags; fl != nil; fl = tl fl)
		if(inbox((hd fl).box, b) && !isabsmark(hd fl))
			return 1;
	return 0;
}

# their start edges at the start of the new line, as takeopens gave them
putopens(ln: ref Ln, mv: list of (ref Box, real, int), l: ref L, y: int)
{
	for(; movedbefore != nil; movedbefore = tl movedbefore) {
		f := hd movedbefore;
		f.x = ir(ln.x);
		ln.frags = f :: ln.frags;
		for(p := l.pending; p != nil; p = tl p)
			if((hd p).frag == f)
				(hd p).sy = y;
	}
	for(; mv != nil; mv = tl mv) {
		(mb, w, level) := hd mv;
		r: list of (ref Box, real, int, int);
		for(l := ln.open; l != nil; l = tl l) {
			if((hd l).t0 == mb)
				r = (mb, ln.x, 1, level) :: r;
			else
				r = hd l :: r;
		}
		ln.open = nil;
		for(; r != nil; r = tl r)
			ln.open = hd r :: ln.open;
		ln.x += w;
		if(w > 0.0 || mb.bl + mb.pl > 0)
			ln.content = 1;
	}
	for(; movedmarks != nil; movedmarks = tl movedmarks) {
		f := hd movedmarks;
		f.x = ir(ln.x);
		ln.frags = f :: ln.frags;
		# its static place is on this line now, below the last
		# (line-breaking-019)
		for(p := l.pending; p != nil; p = tl p)
			if((hd p).frag == f)
				(hd p).sy = y;
	}
}

# close an inline box's fragment on this line
span(ln: ref Ln, b: ref Box, last: int): ref Frag
{
	x := 0.0;
	first := 0;
	level := -1;
	r: list of (ref Box, real, int, int);
	for(l := ln.open; l != nil; l = tl l) {
		(ob, ox, ofirst, olevel) := hd l;
		if(ob == b) {
			x = ox;
			first = ofirst;
			level = olevel;
		} else
			r = hd l :: r;
	}
	ln.open = nil;
	for(; r != nil; r = tl r)
		ln.open = hd r :: ln.open;
	return ref Frag(Fspan, ir(x), 0, ir(ln.x) - ir(x), 0, 0, b, nil, nil, first, last, 0, 0, level, 0, 0, 0.0, 0.0, 0.0, 0);	# ends where the next content starts
}

# the families after a web family f its unicode-range leaves the
# characters of s to, each once
usedfaces(f: ref Typeface, s: string): list of ref Typeface
{
	r: list of ref Typeface;
	for(i := 0; i < len s; i++) {
		c := s[i];
		g := f;
		while(g != nil && g.parts != nil && !inparts(g.parts, c))
			g = g.next;
		if(g == nil || g == f)
			continue;
		for(l := r; l != nil; l = tl l)
			if(hd l == g)
				break;
		if(l == nil)
			r = g :: r;
	}
	return r;
}

inparts(parts: array of ref Fonts->Part, c: int): int
{
	for(i := 0; i < len parts; i++) {
		rg := parts[i].ranges;
		if(rg == nil)
			return 1;
		for(j := 0; j + 1 < len rg; j += 2)
			if(c >= rg[j] && c <= rg[j+1])
				return 1;
	}
	return 0;
}

lineheight(st: ref St, f: ref Typeface): real
{
	case st.lineheight.kind {
	Style->Lnum =>
		return st.lineheight.px * st.fontsize;
	Style->Lpx =>
		return st.lineheight.px;
	}
	if(st.fontsize <= 0.0)
		return 0.0;	# (normal of no size: none, whatever the least face has)
	return f.normal;
}

# an inline box closed over what the line's end drops (spaces, letter
# spacing: w wide at x) ends with the content, its own end edge kept
# (block-in-inline-insert-009's reference: the outer span's border after
# the inner's, a space between them); those after it (move) come back
shrinkspans(spans: list of ref Frag, x, w, move: int)
{
	for(; spans != nil; spans = tl spans) {
		s := hd spans;
		if(s.x <= x && s.x + s.w >= x + w) {
			s.w -= w;
			if(s.x >= x && s.w <= 1)
				s.w = 0;	# the space alone, its width rounded (eol-spaces-bidi-001)
		} else if(move && s.x > x)
			s.x -= w;
	}
}

# Finish a line: drop trailing spaces, close open inline boxes, then
# align vertically (baselines, line-height) and horizontally.
finish(l: ref L, b: ref Box, ln: ref Ln, y, x0, first, forced: int): ref Line
{
	finishh = -1.0;
	# trailing collapsible white space hangs; so does preserved
	# white space at the end of a line (white-space: pre-wrap), which
	# keeps its width but takes no part in alignment (Text 3 §4.1.3)
	hanging: list of ref Frag;
	passed: list of ref Frag;	# inline box edges after the spaces removed: they move back with them (line-edge-white-space-collapse-001)
	cond := 0;	# preserved spaces before a forced break being hung, as far as they are past the line's end
	for(fl := ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(f.kind == Fspan || f.kind == Ftext && f.text == "" && f.w == 0 && isabs(f.box)) {
			# (an absolute's mark too: its static position is where the
			# line ends, before the space removed; remove-block-between-
			# inline-and-abspos)
			passed = f :: passed;
			continue;
		}
		if(f.kind == Ftext && (f.text == " " || f.text == "\u1680") && collapsible(f.box.st) && hanging == nil) {
			# (an ogham space mark, where white space collapses, is
			# removed as a space is: it is the one that shows,
			# trailing-ogham-001 to -003)
			if(f.text != " ")
				f.text = " ";
			dw := fragw(f);
			ln.x -= dw;
			shrinkspans(passed, f.x, ir(dw), !f.box.st.dirrtl);
			if(!f.box.st.dirrtl) {
				# boxes opened after it, still open, start where it did
				# (position-absolute-in-inline-004)
				ro: list of (ref Box, real, int, int);
				for(ol := ln.open; ol != nil; ol = tl ol) {
					(ob, ox, ofirst, olevel) := hd ol;
					if(ox > real f.x)
						ox = rmax(real f.x, ox - dw);
					ro = (ob, ox, ofirst, olevel) :: ro;
				}
				for(ln.open = nil; ro != nil; ro = tl ro)
					ln.open = hd ro :: ln.open;
			}
			f.w = 0;
			f.fw = 0.0;
			continue;
		}
		if(f.kind == Ftext && isblankrun(f.text) && f.box.st.whitespace == Style->Wprewrap && forced && (hanging == nil || cond)) {
			# before a forced break they hang conditionally: what is past
			# the line's end; wholly past it, what hangs before them may
			# hang too (hanging-whitespace-003)
			cond = 1;
			if(ln.x <= cutavail(ln) + 0.01)
				break;
			if(ln.x - fragw(f) < cutavail(ln) - 0.01) {
				ln.x = cutavail(ln);
				break;
			}
			ln.x -= fragw(f);
			hanging = f :: hanging;
			continue;
		}
		if(f.kind == Ftext && isblankrun(f.text) && f.box.st.whitespace == Style->Wprewrap && (!forced || hanging != nil) ||
		   f.kind == Ftext && hangsep(f.text) && hangable(f.box.st) ||
		   f.kind == Ftext && f.text == " " && collapsible(f.box.st)) {
			# (before a forced break, preserved spaces hang only when
			# something hanging unconditionally comes between them:
			# hanging-whitespace-002)
			# so does an ideographic space (Text 3 §4.1.3, other space
			# separators), and a space among them, which is not at
			# the line's end and so is not removed (trailing-ideographic-space-002)
			ln.x -= fragw(f);
			hanging = f :: hanging;
			cond = 0;
			continue;
		}
		break;
	}
	# the letter spacing after the line's last character is trimmed (Text 4 §8.2)
	passed = nil;
	for(fl = ln.frags; fl != nil; fl = tl fl) {
		f := hd fl;
		if(f.kind == Fspan) {
			passed = f :: passed;
			continue;
		}
		if(ishanging(f, hanging) || f.kind == Ftext && f.text == " " && f.w == 0)
			continue;
		if(f.kind == Ftext && f.tls > 0) {
			f.w -= f.tls;
			ln.x -= real f.tls;
			shrinkspans(passed, f.x + f.w, f.tls, 0);
			f.tls = 0;
		}
		break;
	}
	for(; ln.open != nil; )
		ln.frags = span(ln, (hd ln.open).t0, 0) :: ln.frags;
	frags := array[len ln.frags] of ref Frag;
	i := len frags - 1;
	for(fl = ln.frags; fl != nil; fl = tl fl)
		frags[i--] = hd fl;

	# vertical: each fragment's extent above and below the baseline
	sf := face(b.st);
	slh := lineheight(b.st, sf);
	if(first && (fls := firstlinest(b)) != nil && !lhsame(fls.lineheight, b.st.lineheight))
		slh = lineheight(fls, sf);	# ::first-line's line-height is the first line's strut's (grid-item-first-line-001)
	(above, below) := leading(slh, sf.ascent, sf.descent);
	sc := central(b, sf);
	(above, below) = (above - sc, below + sc);
	if(b.st.fontsize <= 0.0 && slh <= 0.0)
		(above, below) = (0.0, 0.0);	# a strut of font-size 0 and no line height: none (position-relative-empty-inline)
	if(turnedlines(b))
		(above, below) = (below, above);	# (turned over: fragmetrics)
	if(!ln.content && !forced) {
		above = 0.0;
		below = 0.0;
	}
	# the line height calculation quirk: in quirks and limited-quirks mode a line with no
	# text takes no strut, nor do the edgeless inline boxes on it, so a
	# cell holding only an image is the image's height (Quirks §3.3).
	# An otherwise empty line a break ends is not one: a <br> takes its height in
	# browsers in quirks mode too, and a preserved newline is preserved
	# white space, so <br><br> and the empty lines of a textarea or a
	# pre keep their height (a wiki's edit form, with no doctype, showed
	# its paragraphs run together).  A block's last line, with no break,
	# still has the quirk.
	# The quirk is each inline box's: the block's own (the strut) and a
	# span's height count only when text is directly in it, as Blink
	# reckons them (a paragraph all of whose text is in a <small> has
	# lines of the small's height, not the paragraph's).
	# A line a break ends with nothing else on it keeps its height (an
	# empty line of <br><br>, a preserved newline); one with a box or
	# text beside the break is as any other (Blink).
	quirky := curdoc != nil && curdoc.quirks != 0 && !(ln.brk && emptyline(frags)) &&
		b.st.display != Style->Dlistitem;	# a list item's lines are strict (whatwg/quirks#38)
	if(quirky && !directtext(frags, b)) {
		above = 0.0;
		below = 0.0;
	}
	# An aligned subtree (a top- or bottom-aligned inline box and all
	# it holds) is placed as one: its extent above and below its
	# baseline is what touches the line's edge, and what is inside
	# keeps its place relative to it (CSS 2.2 §10.8.1).
	subtrees: list of (ref Box, real, real);	# (box, above, below)
	fms := array[len frags] of Fm;	# each fragment's metrics, for placing it below
	# ::first-line aligned to the line box is an aligned subtree of
	# the whole first line, of its own height at least (CSS 2.2 §5.12.1;
	# first-line-pseudo-013, -016); the block is its key
	flva := 0;
	if(first && (flst := firstlinest(b)) != nil && (flst.valign == Style->VAtop || flst.valign == Style->VAbottom)) {
		flva = flst.valign;
		if(turnedlines(b))
			flva = Style->VAtop + Style->VAbottom - flva;
		flf := face(flst);
		(fla, fld) := leading(lineheight(flst, flf), flf.ascent, flf.descent);
		subtrees = extend(subtrees, b, fla, fld);
	}
	for(i = 0; i < len frags; i++) {
		f := frags[i];
		fms[i] = fragmetrics(f, b, sf);
		if(flva != 0) {
			(fa0, fd0, fs0, nil, fan) := fms[i];
			if(fan == nil)
				fms[i] = (fa0, fd0, fs0, flva, b);
		}
		(a, d, shift, nil, anchor) := fms[i];
		f.base = ir(shift);
		if(anchor != nil) {
			subtrees = extend(subtrees, anchor, a - shift, d + shift);
			continue;
		}
		if(quirky && f.kind == Fspan && !vedged(f.box) && !directtext(frags, f.box))
			continue;
		if(quirky && f.kind == Ftext && blanks(f.text))
			continue;	# collapsed white space is no text to the quirk
		if(a - shift > above)
			above = a - shift;
		if(d + shift > below)
			below = d + shift;
	}
	h := ir(above + below);
	finishh = above + below;	# its height unrounded, for endline
	for(i = 0; i < len frags; i++)
		if(frags[i].kind == Fatomic) {
			# a box on it (an inline-block): its edges are whole pixels,
			# and the fraction its baseline makes of the line is none
			# of Chromium's (ECMA-262's contents, 27px lines with a
			# toggle in each, were 28px each); an image scaled to the
			# width that makes the line's top is its own height,
			# fraction and all (ECMA-262's logo on a phone)
			finishh = -1.0;
			k := frags[i].box;
			(a, nil, shift, nil, nil) := fms[i];
			if(k != nil && k.kind == Kreplaced && k.hf != 0.0 && a - shift >= above)
				finishh = real h + k.hf;
			break;
		}
	if(markerline(b, frags)) {
		h = 0;	# shiftmarkers puts the marker at the next block's first baseline
		above = 0.0;
		finishh = -1.0;
	}
	# top- and bottom-aligned things may make the line taller: a
	# top-aligned one below the baseline, a bottom-aligned one above
	# it, each in turn, as Chromium does (vertical-align-121)
	base := ir(linefrac + above);
	if(subtrees != nil) {
		ta := real base;
		td := real (h - base);
		seen: list of ref Box;
		for(i = 0; i < len frags; i++) {
			(nil, nil, nil, va, anchor) := fms[i];
			if(anchor == nil || isin(anchor, seen))
				continue;
			seen = anchor :: seen;
			(sa, sd) := extent(subtrees, anchor);
			if(real ir(sa + sd) > ta + td) {
				if(va == Style->VAbottom)
					ta = real ir(sa + sd) - td;
				else
					td = real ir(sa + sd) - ta;
				finishh = -1.0;
			}
		}
		base = int ta;
		h = int (ta + td);
	}
	line := ref Line(y, h, y + base, frags, nil, b.bl + b.pl + ln.avail, 0);
	if(dbgline) sys->fprint(sys->fildes(2), "LINE y=%d h=%d base=%d lf=%g above=%g below=%g finishh=%g\n", y, h, base, linefrac, above, below, finishh);
	if(clampbal)
		line.right = b.bl + b.pl + int cutavail(ln);
	if(first)
		line.fl = firstlinest(b);
	for(i = 0; i < len frags; i++) {
		f := frags[i];
		(fa, nil, shift, va, anchor) := fms[i];
		fb := real line.base + shift;
		turned := turnedlines(b);
		if(anchor != nil) {
			(sa, sd) := extent(subtrees, anchor);
			case va {
			Style->VAtop =>
				fb = real y + sa + shift;
			Style->VAbottom =>
				fb = real (y + h) - sd + shift;
			}
		}
		case f.kind {
		Ftext =>
			c := central(b, f.face);
			f.base = ir(fb + c);
			f.y = ir(fb + c - f.face.ascent);
			if(turned) {
				f.y = ir(fb - c - f.face.descent);	# (its glyphs' ascent below, until turned over: fragmetrics)
				f.base = f.y + ir(f.face.ascent);
			}
			f.h = ir(f.face.ascent + f.face.descent);
		Fatomic =>
			k := f.box;
			f.y = ir(fb) - ir(fa) + k.mt;	# (its baseline as fragmetrics has it: turned over, or a vertical line's middle)
			k.y = f.y;
		Fspan =>
			k := f.box;
			fc := face(k.st);
			c := central(b, fc);
			(fa, fd) := (fc.ascent, fc.descent);
			if(k.st.fontsize <= 0.0)
				(fa, fd) = (0.0, 0.0);	# font-size 0: no content area, whatever the least face has (position-relative-empty-inline)
			f.base = ir(fb + c);
			f.y = ir(fb + c - fa) - k.pt - k.bt;
			if(turned) {
				f.y = ir(fb - c - fd) - k.pt - k.bt;
				f.base = f.y + k.pt + k.bt + ir(fa);
			}
			f.h = ir(fa + fd) + k.pt + k.bt + k.pb + k.bb;
		}
	}
	# hanging punctuation: an opening mark at the first line's start
	# hangs before the start edge, the content moving back by its
	# width; a closing mark at the last line's end hangs past the end
	# edge, the line measured without it (Text 3 §5.3)
	hangfirst, hanglast: ref Frag;
	if(first)
		for(i = 0; i < len frags; i++) {
			f := frags[i];
			if(f.kind == Fspan)
				continue;
			if(f.kind == Ftext && f.hang == 1 && f.w > 0) {
				hangfirst = f;	# took no room on the line; moves before the start edge below
				if(!b.st.dirrtl)
					f.x -= f.w;
			}
			break;
		}
	if(forced)
		for(i = len frags - 1; i >= 0; i--) {
			f := frags[i];
			if(f.kind == Fspan || f.kind == Ftext && f.text == " " && f.w == 0)
				continue;
			if(f.kind == Ftext && f.hang == 2 && f.w > 0) {
				hanglast = f;
				ln.x -= fragw(f);	# measured without it: it hangs past the end edge
			}
			break;
		}
	# horizontal alignment, in the width unrounded where the block is
	# as wide as its text rounded: no fraction over or short
	extra := real ln.avail + fitfrac(b, ln.avail) - ln.x;
	align := b.st.align;
	if(forced) {
		# the last line: text-align-last's, or, under justify, start (Text 3 §7.2; text-align-last-center)
		if(b.st.alignlast != Style->Aauto)
			align = b.st.alignlast;
		else if(align == Style->Ajustify)
			align = Style->Astart;
	}
	if(align == Style->Ajustify && b.st.textjustify == 1)
		align = Style->Astart;	# text-justify: none (text-justify-none-001)
	off := 0.0;
	if(extra != 0.0 && align != Style->Ajustify)
		extra += ownfrac(b, ln.avail);
	if(ln.para % 2 == 1 && align == Style->Aend)
		align = Style->Aleft;	# the end of a right-to-left line is its left
	# a line too long for its box is start-aligned: what does not fit
	# overflows its end (Text 3 §7.1; text-indent-overflow)
	ltrover := extra < 0.0 && !b.st.dirrtl && ln.para % 2 == 0;
	case align {
	Style->Aright or Style->Aend =>
		off = extra;
		if(b.st.dirrtl)
			off -= ln.indent;	# the indent is at the start, the right
		if(ltrover)
			off = 0.0;
	Style->Acenter =>
		if(ltrover)
			;
		else
		# a half pixel left over goes after, as an auto margin's and a
		# flex item's centring has it (free/2): a box of odd width
		# centred either way is on the same pixel
		off = extra/2.0 - 1.0/128.0;
	Style->Ajustify =>
		if(b.st.textjustify == 3 || b.st.textjustify == 0 && cjkline(frags, hanging)) {
			# inter-character: every gap between characters (and
			# atomic inlines) on the line takes an equal share
			# (text-justify-inter-character-001); a word is cut into
			# its characters to be moved apart
			(nf, pts) := charsplit(frags, hanging);
			if(len pts > 1 && extra > 0.0) {
				frags = nf;
				per := extra / real (len pts - 1);
				for(i = 0; i < len frags; i++) {
					f := frags[i];
					(ns, ne) := (0, 0);
					for(k := 1; k < len pts; k++) {
						if(f.kind == Fspan && pts[k] <= f.x || f.kind != Fspan && pts[k] < f.x + 1)
							ns++;
						if(f.kind == Fspan && pts[k] < f.x + f.w)
							ne++;
					}
					if(f.kind == Fspan)
						f.w += ir(real ne * per) - ir(real ns * per);
					else
						f.fx += real ns * per - real ir(real ns * per);	# glyphs where they fall, unrounded
					f.x += ir(real ns * per);
				}
			}
			break;
		}
		# only the spaces after the last tab expand: the tab stops
		# before it must stay where they are (CSS Text 3 §7.3)
		from := 0;
		nsp := 0;
		for(i = 0; i < len frags; i++) {
			f := frags[i];
			if(f.kind != Ftext)
				continue;
			if(f.text == "\t") {
				from = i;
				nsp = 0;
			} else if(jspace(f, hanging))
				nsp++;
		}
		if(nsp > 0 && extra > 0.0) {	# (a last line is here only when text-align-last says justify)
			per := extra / real nsp;
			acc := 0.0;
			spx: list of int;	# where the widened spaces were, for the spans round them
			for(i = from; i < len frags; i++) {
				f := frags[i];
				if(jspace(f, hanging))
					spx = f.x :: spx;
			}
			for(i = from; i < len frags; i++) {
				f := frags[i];
				if(f.kind == Fspan) {
					# a span's box is made after its content: it moves by
					# the spaces before it and grows by those in it
					(ns, ne) := (0, 0);
					for(sl := spx; sl != nil; sl = tl sl) {
						if(hd sl < f.x)
							ns++;
						if(hd sl < f.x + f.w)
							ne++;
					}
					f.w += ir(real ne * per) - ir(real ns * per);
					f.x += ir(real ns * per);
					f.jx += Jxunit * ir(real ns * per);
					continue;
				}
				f.x += ir(acc);
				if(f.kind == Ftext) {
					f.fx += acc - real ir(acc);	# glyphs where they fall, unrounded, as inter-character has them (text-align-last-justify)
					f.jx += int (acc * real Jxunit);	# (rounded)
				} else
					f.jx += Jxunit * ir(acc);
				if(jspace(f, hanging)) {
					acc += per;
					f.w += ir(per);
				}
			}
		}
	}
	if(ln.para % 2 == 1 && align == Style->Astart)
		off = extra - ln.indent;	# the start is the right; the indent is there
	else if(ln.para % 2 == 1 && align == Style->Ajustify)
		off = -real ln.indent;	# justified from the end edge; the indent, taken at the start, moves the content the other way
	if(off < 0.0 && !b.st.dirrtl)
		off = 0.0;	# too wide: the content overflows the end edge, the right in a left-to-right block, the left in a right-to-left one (hyphens-shaping-001)
	else if(b.st.dirrtl && extra < 0.0 && off > extra)
		off = extra;
	for(i = 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind == Ftext && f.box.kind == Kmarker && !f.box.st.listinside && ln.para % 2 == 0 && !b.st.dirrtl) {
			# an outside marker is at the line's start however its text
			# is aligned (list-style-position-018); alone on its line,
			# with no line box of the item's own, at the content box's
			# start, whatever floats there are (Blink's
			# PositionListMarkerWithoutLineBoxes; display-flow-root-list-item-001)
			f.x += x0;
			if(f.box.node != b.node && ln.indent != 0.0)
				f.x -= ir(ln.indent);	# an ancestor item's, in a block's first line: that block's text-indent moves the line, not it (outside-marker-with-text-indent)
			if(len frags == 1 && isbfc(b))
				f.x -= ln.left - ln.mshift;	# (less what was taken off it already; only its own floats: a sibling float before it still moves it, list-style-applies-to-017)
			continue;
		}
		if(f.kind == Ftext && f.box.kind == Kmarker && !f.box.st.listinside && ln.para % 2 == 1 && b.st.dirrtl) {
			# in a right-to-left item, past the line's right edge as
			# far as it was before its start (list-style-type-string-003)
			if(f.box.img == nil && !symbolmarker(f.box)) {
				# a string's glyphs from where its end mirrored falls, unrounded
				r := real (x0 + ln.avail) - (real f.x + f.fx - f.wfx + f.fw);
				f.x = ir(r);
				f.fx = f.wfx + r - real f.x;
				# its spaces at the end are its last at the paragraph's
				# level, at its left: its glyphs after them (UAX #9 L1;
				# list-style-type-string-007)
				e := len f.text;
				while(e > 0 && f.text[e-1] == ' ')
					e--;
				if(e > 0 && e < len f.text && f.face != nil)
					f.fx += f.face.width(f.text[e:]);
				continue;
			}
			f.x = x0 + ln.avail - (f.x + f.w);
			f.fx = f.wfx;	# (its glyphs from there, whole)
			continue;
		}
		if(f.kind == Ftext) {
			# its glyphs moved by the offset, unrounded
			r := real f.x + f.fx + off;
			f.x = x0 + ir(r);
			f.fx = r - real ir(r);
		} else {
			f.x += x0 + ir(off);
			if(f.kind == Fatomic && ln.para % 2 == 1)
				f.fx += off - real ir(off);	# where it falls, unrounded, for the reordering to place the runs beside it from (list-style-type-string-003)
		}
	}
	if(ln.para % 2 == 0 && !b.st.dirrtl)
		markerorder(frags);
	relativeinlines(frags, ln.avail);
	hw := 0;
	for(hl := hanging; hl != nil; hl = tl hl) {	# set aside while the rest is ordered
		hw += (hd hl).w;
		(hd hl).w = 0;
	}
	frags = reorderline(frags, ln.para, hanging == nil && hanglast == nil && align != Style->Ajustify);
	line.frags = frags;
	if(b.st.dirrtl) {
		# the hanging marks in a right-to-left line: the opening one
		# past the right edge, the closing one past the left, the rest
		# of the line keeping to the right edge
		# (the opening mark is already past the right edge: it took no
		# room, so the reorder put it after everything)
		if(hanglast != nil)
			for(i = 0; i < len frags; i++)
				frags[i].x -= hanglast.w;
	}
	if(hanging != nil) {
		# then past the line's end: the right in a left-to-right paragraph,
		# the left in a right-to-left one
		lo := 1 << 30;
		hi := -(1 << 30);
		for(i = 0; i < len frags; i++) {
			f := frags[i];
			if(f.kind == Fspan || ishanging(f, hanging) || f.kind == Ftext && f.w == 0)
				continue;	# a collapsed space among the hanging ones keeps its old place, which is not the line's end (trailing-ideographic-space-002)
			if(f.x < lo)
				lo = f.x;
			if(f.x + f.w > hi)
				hi = f.x + f.w;
		}
		if(hi < lo) {
			lo = x0 + ir(off);
			hi = lo;
		}
		for(hl = hanging; hl != nil; hl = tl hl) {
			f := hd hl;
			f.w = ir(f.face.width(f.text));
			if(ln.para % 2 == 1) {
				lo -= f.w;
				f.x = lo;
			} else {
				f.x = hi;
				hi += f.w;
			}
			# the inline boxes it is in reach out to it: its background is theirs
			for(i = 0; i < len frags; i++) {
				sp := frags[i];
				if(sp.kind != Fspan || !inbox(f.box, sp.box))
					continue;
				if(f.x < sp.x) {
					sp.w += sp.x - f.x;
					sp.x = f.x;
				}
				if(f.x + f.w > sp.x + sp.w)
					sp.w = f.x + f.w - sp.x;
			}
		}
	}
	for(i = 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind == Fatomic) {
			f.box.x = f.x;
			relative(f.box, ln.avail, -1);
		}
	}
	return line;
}

# position: relative on an inline box moves its fragments and what
# they hold (CSS 2.2 §9.4.3); the line is laid out as if it were
# static.  Membership is by the fragments' places before any move, so
# that a box inside a moved box moves with it and then by its own.
relativeinlines(frags: array of ref Frag, cbw: int)
{
	n := len frags;
	ox := array[n] of int;
	for(i := 0; i < n; i++)
		ox[i] = frags[i].x;
	for(i = 0; i < n; i++) {
		f := frags[i];
		if(f.kind != Fspan)
			continue;
		st := f.box.st;
		if(st.position != Style->Prelative)
			continue;
		dx := 0;
		dy := 0;
		if(st.left.kind != Style->Lauto)
			dx = res(st.left, cbw);
		else if(st.right.kind != Style->Lauto)
			dx = -res(st.right, cbw);
		if(st.top.kind != Style->Lauto && st.top.pct == 0.0)
			dy = ir(st.top.px);
		else if(st.bottom.kind != Style->Lauto && st.bottom.pct == 0.0)
			dy = -ir(st.bottom.px);
		if(dx == 0 && dy == 0)
			continue;
		for(k := 0; k < n; k++) {
			g := frags[k];
			if(g == f || g.kind == Fspan)
				continue;
			if(ox[k] >= ox[i] && ox[k] + g.w <= ox[i] + f.w)
				shiftfrag(g, dx, dy);
		}
		shiftfrag(f, dx, dy);
	}
}

shiftfrag(g: ref Frag, dx, dy: int)
{
	g.x += dx;
	g.y += dy;
	g.base += dy;
	if(g.kind == Fatomic)
		g.box.y += dy;
}

# ---- bidi (UAX #9 through CSS Writing Modes 3 §2) ----

# The items of a block container's inline content with their bidi
# levels resolved: the whole content is one paragraph (forced breaks
# separate paragraphs), inline boxes with unicode-bidi add the
# controls the property stands for, and a word whose characters come
# out at different levels is split so that each item has one.  Also
# the paragraph's level.  Content with nothing right-to-left in it is
# left as it is.
# Cursive text shaped across an inline box's edge (CSS Text 3 §8.3):
# where a word ends and the next begins with nothing between them but
# edges of no width, each gets a zero width joiner on that side, so
# the font joins them as if they were one word.
joinruns(items: list of ref Item)
{
	if(bidi == nil)
		return;
	prev: ref Item;	# the word before, unless something with width intervened
	shy := 0;	# a soft hyphen came between: a line may end there, so no kerning across it (shy-styling-001)
	for(l := items; l != nil; l = tl l) {
		it := hd l;
		case it.kind {
		Iword =>
			if(prev != nil && len prev.text > 0 && len it.text > 0 && prev.face == it.face &&
			   (k := it.face.ligspan(prev.text, it.text)) > 0) {
				# a ligature across the edge: its characters move to
				# the first word, so one glyph can stand for them
				prev.text += it.text[0:k];
				it.text = it.text[k:];
				rewidth(prev);
				rewidth(it);
				if(it.text == "")
					continue;	# wholly taken: the word before is still the one to join to
			}
			if(prev != nil && len prev.text > 0 && len it.text > 0 && joins(prev.text[len prev.text - 1], it.text[0])) {
				prev.text[len prev.text] = 16r200D;
				rewidth(prev);
				z := "";
				z[0] = 16r200D;
				it.text = z + it.text;
				rewidth(it);
			}
			if(prev != nil && !shy && len prev.text > 0 && len it.text > 0 && prev.face == it.face &&
			   prev.box.st.letterspacing == 0.0 && it.box.st.letterspacing == 0.0 &&
			   unboxed(prev.box, it.box))
				prev.w += kernpair(it.face, prev.text[len prev.text - 1], it.text[0]);
			prev = it;
			shy = 0;
		Iopen or Iclose =>
			# an edge with width, a box raised or lowered, or a bidi
			# isolation boundary breaks the shaping (boundary-shaping-002, -008)
			if(it.w > 0.0 && (it.box == nil || it.box.kind != Kinline) || it.box != nil && it.box.kind == Kinline &&
			   (inlineedged(it.box.st, prev, it.kind == Iopen) || it.box.st.valign != Style->VAbaseline || it.box.st.unicodebidi == Style->UBisolate ||
			    it.box.st.unicodebidi == Style->UBisolateoverride || it.box.st.unicodebidi == Style->UBplaintext))
				prev = nil;
		Ispace =>
			if(it.text != "\u00AD")
				prev = nil;	# a soft hyphen is transparent to joining (hyphens-shaping-001)
			else
				shy = 1;
		* =>
			prev = nil;
		}
	}
}

# has an inline box a margin, border or padding on the side that faces
# the text before its open (open) or after its close?  Edges are
# physical: in right-to-left text the box's right side faces what
# precedes it (boundary-shaping-009, where it.w has the other side)
inlineedged(st: ref Style->St, prev: ref Item, open: int): int
{
	rtl := 0;
	if(prev != nil && len prev.text > 0) {
		c := bidi->class(prev.text[len prev.text - 1]);
		rtl = c == Bidi->R || c == Bidi->AL;
	}
	if(rtl == open)
		return st.br != 0 || lennz(st.mr) || lennz(st.pr);
	return st.bl != 0 || lennz(st.ml) || lennz(st.pl);
}

lennz(l: Style->Len): int
{
	return l.px != 0.0 || l.pct != 0.0 || l.e != nil;
}

# do the inline boxes a run crosses from a to b draw nothing round
# their text? it is shaped across their edges then (bidi-005a's
# reference: sibling spans with borders above and below are not kerned
# together, as the test's, which bidi puts side by side, are not)
unboxed(a, b: ref Box): int
{
	for(x := a; x != nil; x = x.parent)
		if(isanc(x, b))
			break;
	if(x == nil)
		return 0;
	return drawsnone(a, x) && drawsnone(b, x);
}

# do the inline boxes from y up to x have no border?  (a box of text
# carries its element's style, and draws none: block-in-inline-insert-013)
drawsnone(y, x: ref Box): int
{
	for(; y != x; y = y.parent)
		if(y.kind == Kinline && (y.st.bt != 0 || y.st.bb != 0 || y.st.bl != 0 || y.st.br != 0))
			return 0;
	return 1;
}

# is a b or an ancestor of it?
isanc(a, b: ref Box): int
{
	for(; b != nil; b = b.parent)
		if(b == a)
			return 1;
	return 0;
}

# the kerning between a and b, which one run shapes across an inline
# box's edge as it does within a word (block-in-inline-insert-013:
# "Two" and ::after's "Three", kerned "oT" as one text node is)
kernpair(f: ref Typeface, a, b: int): real
{
	if(a >= 16r2E80 || b >= 16r2E80 || a <= ' ' || b <= ' ' || a == 16r200D || b == 16r200D)
		return 0.0;
	s := "";
	s[0] = a;
	t := "";
	t[0] = b;
	return f.width(s + t) - f.width(s) - f.width(t);
}

# does a letter a, followed by b, join with it?
joins(a, b: int): int
{
	ja := bidi->joining(a);
	jb := bidi->joining(b);
	return (ja == Bidi->JD || ja == Bidi->JL || ja == Bidi->JC) && (jb == Bidi->JD || jb == Bidi->JR || jb == Bidi->JC);
}

rewidth(it: ref Item)
{
	n := spacedn(it.text);
	it.w = tw(it.face, it.text, it.box.st.letterspacing) + it.box.st.letterspacing * real n;
}

bidiitems(b: ref Box, items: list of ref Item): (list of ref Item, int)
{
	st := b.st;
	if(bidi == nil)
		return (items, 0);
	# a block container's override holds for its inline content
	# (css-writing-modes 2.4), each paragraph of it
	ovr := 0;
	if(st.unicodebidi == Style->UBoverride || st.unicodebidi == Style->UBisolateoverride) {
		ovr = 16r202D;	# LRO
		if(st.dirrtl)
			ovr = 16r202E;	# RLO
	}
	need := st.dirrtl || ovr || st.unicodebidi == Style->UBplaintext;
	for(l := items; l != nil && !need; l = tl l) {
		it := hd l;
		case it.kind {
		Iword or Ispace =>
			for(i := 0; i < len it.text; i++)
				if(it.text[i] >= 16r590 && rtlish(it.text[i])) {
					need = 1;
					break;
				}
		Iopen =>
			if(it.box.st.unicodebidi != Style->UBnormal)
				need = 1;
		}
	}
	if(!need)
		return (items, 0);
	# the paragraph's characters, and where each item's are
	n := 0;
	for(l = items; l != nil; l = tl l)
		n += len (hd l).text + 4;
	text := array[n] of int;
	n = 0;
	starts: list of int;	# reversed; one per item
	for(l = items; l != nil; l = tl l) {
		it := hd l;
		starts = n :: starts;
		case it.kind {
		Iword or Ispace =>
			if(it.text == "")
				text[n++] = 16r200B;
			for(i := 0; i < len it.text; i++)
				text[n++] = it.text[i];
		Iatomic =>
			text[n++] = 16rFFFC;
		Ibreak =>
			text[n++] = 16r2029;
		Iopen =>
			n = controls(text, n, it.box.st, 1);
		Iclose =>
			n = controls(text, n, it.box.st, 0);
		}
	}
	# each paragraph (forced breaks separate them) resolved on its own:
	# under plaintext each takes its direction from its own first
	# strong character (P2, P3)
	dir := st.dirrtl;
	if(st.unicodebidi == Style->UBplaintext)
		dir = -1;
	lev := array[n] of int;
	plev := array[n] of int;	# the paragraph level at each character
	para := 0;
	prevpl := st.dirrtl;
	for(ps := 0; ps < n; ) {
		pe := ps;
		while(pe < n && text[pe] != 16r2029)
			pe++;
		if(pe < n)
			pe++;	# the separator belongs to its paragraph
		seg := text[ps:pe];
		sl: array of int;
		if(ovr) {
			os := array[len seg + 1] of int;
			os[0] = ovr;
			os[1:] = seg;
			sl = bidi->levels(os, dir)[1:];
		} else
			sl = bidi->levels(seg, dir);
		pl := dir;
		if(pl < 0) {
			pl = bidi->basedir(seg);
			if(pl < 0) {
				# no strong character: the paragraph before's
				# direction, the box's for the first (bidi-lines-002)
				pl = prevpl;
				if(ovr) {
					os := array[len seg + 1] of int;
					os[0] = ovr;
					os[1:] = seg;
					sl = bidi->levels(os, pl)[1:];
				} else
					sl = bidi->levels(seg, pl);
			}
		}
		prevpl = pl;
		for(i := ps; i < pe; i++) {
			lev[i] = sl[i - ps];
			plev[i] = pl;
		}
		if(ps == 0)
			para = pl;
		ps = pe;
	}
	# back to items, words split where their level changes
	sa := array[len starts] of int;
	for(i := len sa - 1; starts != nil; starts = tl starts)
		sa[i--] = hd starts;
	r: list of ref Item;
	i = 0;
	for(l = items; l != nil; l = tl l) {
		it := hd l;
		s := sa[i++];
		if(it.kind == Iword && len it.text > 1) {
			a := 0;
			while(a < len it.text) {
				e := a + 1;
				while(e < len it.text && lev[s + e] == lev[s + a])
					e++;
				piece := it;
				if(a > 0 || e < len it.text) {
					piece = ref *it;
					piece.text = it.text[a:e];
					piece.w = partwidth(it, a, e);
					if(a > 0)
						piece.nowrap = 1;	# still one word: no break inside it
				}
				piece.level = lev[s + a];
				piece.para = plev[s + a];
				revwidth(piece);
				r = piece :: r;
				a = e;
			}
			continue;
		}
		if(s < n) {
			it.level = lev[s];
			it.para = plev[s];
			if(it.kind == Iword)
				revwidth(it);
		} else {
			it.level = para;
			it.para = para;
		}
		r = it :: r;
	}
	out: list of ref Item;
	for(; r != nil; r = tl r)
		out = hd r :: out;
	return (out, para);
}

# whether c can make a left-to-right paragraph's levels other than 0:
# a strong right-to-left character, an Arabic number, or an explicit
# embedding, override or isolate.  Without one, every level is 0 (UAX
# #9: W7 makes European numbers L, N1 and N2 give neutrals the
# paragraph's direction), so dashes, quotes and the like above U+0590
# do not need the algorithm, which was a tenth of the time Wikipedia's
# English pages took
rtlish(c: int): int
{
	case bidi->class(c) {
	Bidi->R or Bidi->AL or Bidi->AN or
	Bidi->LRE or Bidi->LRO or Bidi->RLE or Bidi->RLO or Bidi->PDF or
	Bidi->LRI or Bidi->RLI or Bidi->FSI or Bidi->PDI =>
		return 1;
	}
	return 0;
}

# the width of a word's characters [a:e), letter-spacing included
# Text a right-to-left run holds that is written left to right (Latin
# under an override) is shaped reversed, left to right, as HarfBuzz
# shapes a script against its native direction: its kerning is that of
# the pairs as they are seen (unicode-bidi-003: "Te", not "eT")
revltr(s: string): int
{
	if(len s < 2)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] >= 16r300)
			return 0;
	return 1;
}

reversed(s: string): string
{
	r := "";
	for(i := len s - 1; i >= 0; i--)
		r[len r] = bidi->mirror(s[i]);
	return r;
}

# an item's width as it is drawn, once its level is known
revwidth(it: ref Item)
{
	if(it.level % 2 == 0 || !revltr(it.text) || it.face == nil)
		return;
	fw := it.face.width(it.text);
	rw := it.face.width(reversed(it.text));
	it.w += rw - fw;
}

partwidth(it: ref Item, a, e: int): real
{
	if(a == 0 && e == len it.text)
		return it.w;
	# bidi controls have no glyph and take no letter-spacing (bidi-005)
	fw := it.face.width(noignorable(it.text));
	pt := it.text[a:e];
	pw := it.face.width(noignorable(pt));
	extra := it.w - fw;	# letter-spacing over the word
	if(extra != 0.0 && (n := spacedn(it.text)) > 0)
		pw += extra * real spacedn(pt) / real n;
	return pw;
}

# the bidi control characters an inline box's unicode-bidi stands for
# at its start (open) or end, into text at n
controls(text: array of int, n: int, st: ref St, open: int): int
{
	case st.unicodebidi {
	Style->UBembed =>
		if(open) {
			if(st.dirrtl)
				text[n++] = 16r202B;	# RLE
			else
				text[n++] = 16r202A;	# LRE
		} else
			text[n++] = 16r202C;	# PDF
	Style->UBisolate =>
		if(open) {
			if(st.dirrtl)
				text[n++] = 16r2067;	# RLI
			else
				text[n++] = 16r2066;	# LRI
		} else
			text[n++] = 16r2069;	# PDI
	Style->UBoverride =>
		if(open) {
			if(st.dirrtl)
				text[n++] = 16r202E;	# RLO
			else
				text[n++] = 16r202D;	# LRO
		} else
			text[n++] = 16r202C;
	Style->UBisolateoverride =>
		if(open) {
			text[n++] = 16r2068;	# FSI
			if(st.dirrtl)
				text[n++] = 16r202E;
			else
				text[n++] = 16r202D;
		} else {
			text[n++] = 16r202C;
			text[n++] = 16r2069;
		}
	Style->UBplaintext =>
		if(open)
			text[n++] = 16r2068;	# FSI
		else
			text[n++] = 16r2069;
	}
	return n;
}

breakspaces(f: ref Frag): int
{
	return f.box != nil && f.box.st != nil && f.box.st.whitespace == Style->Wbreakspaces;
}

# L1 and L2 for a line: its text and atomic fragments, in logical
# order with their levels, take their visual order; trailing white
# space takes the paragraph level.  Inline boxes' fragments then
# cover what they hold.
# a thing on a line with a place in the visual order: a text or
# atomic fragment, or the start or end edge (margin, border, padding)
# of an inline box's fragment
Vis: adt {
	frag:	ref Frag;
	edge:	int;		# 0 content, 1 start edge, 2 end edge
	logx:	int;		# logical place
	x, w:	int;		# visual place, and width
	level:	int;
	logr, fx:	real;	# the logical place unrounded; the fraction of the visual place (Frag.fx)
};

# An outside marker's string in runs of several directions: the runs
# in their visual order (UAX #9 L2) where the first one began, in a
# left-to-right line (list-style-type-string-005a, its lines aside)
markerorder(frags: array of ref Frag)
{
	for(i := 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind != Ftext || f.box == nil || f.box.kind != Kmarker || f.box.st.listinside)
			continue;
		odd := 0;
		for(j := i; j < len frags; j++) {
			g := frags[j];
			if(g.kind != Ftext || g.box != f.box)
				break;
			odd |= g.level % 2;
		}
		n := j - i;
		if(n > 1 && odd) {
			lev := array[n] of int;
			for(k := 0; k < n; k++)
				lev[k] = frags[i+k].level;
			for(k = n - 1; k >= 0 && isblankrun(frags[i+k].text); k--)
				lev[k] = 0;	# L1: its trailing spaces at the line's level
			order := bidi->reorder(lev);
			x := real frags[i].x + frags[i].fx;
			for(k = 0; k < n; k++) {
				g := frags[i+order[k]];
				g.x = ir(x);
				g.fx = x - real g.x;
				g.wfx = 0.0;
				x += g.fw;
			}
		}
		i = j - 1;
	}
}

reorderline(frags: array of ref Frag, para: int, keep: int): array of ref Frag
{
	any := para % 2;
	for(i := 0; i < len frags; i++)
		if(frags[i].kind != Fspan && frags[i].level % 2 == 1 ||
		   frags[i].kind == Fspan && frags[i].box.st.dirrtl != para % 2 && (frags[i].first || frags[i].last))
			any = 1;	# (a right-to-left box's start edge is its right, whatever the line's order: rtl-span-only)
	if(!any)
		return frags;
	# each inline box fragment's logical place, before anything moves
	logs := array[len frags] of (int, int);
	for(i = 0; i < len frags; i++)
		logs[i] = (frags[i].x, frags[i].w);
	# The content in logical order, without the edges of the inline
	# boxes: those go back in afterwards, at the ends of each box.  An
	# isolate's controls are there, at the level outside it, so that
	# its content and its neighbours are reversed as separate runs.
	vl: list of ref Vis;
	n := 0;
	x0 := 1 << 30;
	for(i = 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind == Fatomic) {
			# an atomic inline by its margin box: its margins go
			# with it, each on its own side, when the line turns
			# (an inline-block's in a right-to-left line)
			k := f.box;
			if(f.x - k.ml < x0)
				x0 = f.x - k.ml;
			vl = ref Vis(f, 0, f.x - k.ml, f.x - k.ml, f.w + k.ml + k.mr, f.level, real (f.x - k.ml) + f.fx, 0.0) :: vl;
			n++;
			continue;
		}
		if(f.kind == Ftext && f.box.kind == Kmarker && !f.box.st.listinside)
			continue;	# an outside marker is beside the line, not in its order (finish places it)
		if(f.x < x0)
			x0 = f.x;
		if(f.kind == Fspan) {
			if(f.level < 0 || !isolating(f.box.st.unicodebidi))
				continue;
			if(f.first) {
				vl = ref Vis(f, 1, f.x, f.x, 0, f.level, real f.x, 0.0) :: vl;
				n++;
			}
			if(f.last) {
				vl = ref Vis(f, 2, f.x + f.w, f.x + f.w, 0, f.level, real (f.x + f.w), 0.0) :: vl;
				n++;
			}
			continue;
		}
		vl = ref Vis(f, 0, f.x, f.x, f.w, f.level, real f.x + f.fx, 0.0) :: vl;
		n++;
	}
	if(n == 0)
		return frags;
	v := array[n] of ref Vis;
	for(k := n - 1; vl != nil; vl = tl vl)
		v[k--] = hd vl;
	for(i = 1; i < n; i++)
		for(j := i; j > 0 && visbefore(v[j], v[j-1]); j--)
			(v[j], v[j-1]) = (v[j-1], v[j]);
	lev := array[n] of int;
	for(i = 0; i < n; i++)
		lev[i] = v[i].level;
	# L1: trailing white space at the paragraph level
	# (not spaces under break-spaces: they do not hang, and stay where
	# the run put them: trailing-space-and-text-alignment-rtl-004)
	for(k = n - 1; k >= 0 && (v[k].edge != 0 || v[k].frag.kind == Ftext && isblankrun(v[k].frag.text) && !breakspaces(v[k].frag)); k--)
		lev[k] = para;
	order := bidi->reorder(lev);
	if(keep && sameorder(v, order, frags))
		return frags;	# nothing moves: the logical placement, offset and rounded as a left-to-right line's, stands (bidi-span-003)
	# each one's room is up to the next one's logical place, less any
	# edges between, unrounded: each is placed where its run's glyphs
	# would be, rounded once (Frag.fx), as one run of them drawn whole
	room := array[n] of real;
	for(k = 0; k < n; k++) {
		room[k] = fragrw(v[k]);
		if(v[k].edge == 0 && v[k].w == 0 && v[k].frag.kind == Ftext && len v[k].frag.text > 0 && isblankrun(v[k].frag.text))
			room[k] = 0.0;	# hanging (set to no width) or removed: no room, wherever it was (trailing-space-and-text-alignment-rtl-001)
		else if(k + 1 < n)
			room[k] = v[k+1].logr - v[k].logr - real edgesin(frags, v[k].logx + v[k].w, v[k+1].logx);
	}
	x := real x0;
	if(v[0].logx == x0)
		x = v[0].logr;
	for(k = 0; k < n; k++) {
		e := v[order[k]];
		e.x = ir(x);
		e.fx = x - real e.x;
		x += room[order[k]];
	}
	# An inline box covers its content wherever that is now.  Its start
	# edge goes at the line-left end of that if the box is left-to-right,
	# at the line-right end if not; the end edge at the other.  Inner
	# boxes first (the fragments come in closing order), so that an
	# outer box covers their edges too.
	for(i = 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind != Fspan)
			continue;
		lo := 1 << 30;
		hi := -(1 << 30);
		for(k = 0; k < n; k++) {
			e := v[k];
			if(oldin(e, f)) {
				if(e.x < lo)
					lo = e.x;
				# a run's end where its glyphs end, unrounded, rounded
				# once, for an edge drawn after it (bidi-001)
				he := e.x + e.w;
				if(rightedge(f) && f.box.mr + f.box.br + f.box.pr > 0 &&
				   k < len room && e.edge == 0 && e.frag.kind == Ftext && room[k] > 0.0)
					he = e.x + ir(e.fx + room[k]);
				if(he > hi)
					hi = he;
			}
		}
		if(hi < lo)
			continue;
		b := f.box;
		el := 0;
		er := 0;
		if(leftedge(f))
			el = b.ml + b.bl + b.pl;
		if(rightedge(f))
			er = b.mr + b.br + b.pr;
		if(el > 0) {
			for(k = 0; k < n; k++)
				if(v[k].x >= lo)
					v[k].x += el;
			shiftspans(frags, i, lo, el);	# (inner boxes placed already: bidi-span-003)
			v = append(v, ref Vis(f, 1, f.x, lo, el, 0, real f.x, 0.0));
			n++;
			hi += el;
		}
		if(er > 0) {
			for(k = 0; k < n; k++)
				if(v[k].x >= hi)
					v[k].x += er;
			shiftspans(frags, i, hi, er);
			v = append(v, ref Vis(f, 2, f.x + f.w - er, hi, er, 0, real (f.x + f.w - er), 0.0));
			n++;
		}
		f.x = lo;
		f.w = hi + er - lo;
	}
	for(k = 0; k < n; k++)
		if(v[k].edge == 0) {
			f := v[k].frag;
			f.x = v[k].x;
			if(f.kind == Fatomic)
				f.x += f.box.ml;
			f.fx = v[k].fx;	# its glyphs where it now is, unrounded
		}
	return splitspans(frags, logs, v);
}

# whether the reordering keeps the line as it is: what has width in
# logical order left to right, and every inline box's edges where its
# logical placement put them (a right-to-left box's only when it is
# whole on the line with its sides alike)
sameorder(v: array of ref Vis, order: array of int, frags: array of ref Frag): int
{
	last := -1;
	for(k := 0; k < len order; k++) {
		e := v[order[k]];
		if(e.edge == 0 && e.frag.kind == Fatomic)
			return 0;
		if(e.w == 0 && e.edge == 0) {
			if(e.frag.kind != Ftext || len e.frag.text == 0 || !isblankrun(e.frag.text))
				return 0;
			continue;
		}
		if(order[k] < last)
			return 0;
		last = order[k];
	}
	for(i := 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind != Fspan || !f.box.st.dirrtl)
			continue;
		b := f.box;
		if(f.first != f.last || f.first && b.ml + b.bl + b.pl != b.mr + b.br + b.pr)
			return 0;
	}
	return 1;
}

# the inline box fragments before i, placed already, that are at or
# past x: moved by d, as the content they cover was
shiftspans(frags: array of ref Frag, i, x, d: int)
{
	for(j := 0; j < i; j++)
		if(frags[j].kind == Fspan && frags[j].x >= x)
			frags[j].x += d;
}

# An inline box whose content the reordering has parted, other content
# now between (bidi-001: an override opened in a box and closed after
# it), is in as many pieces as there are runs of its own; the leftmost
# carries its left edge, the rightmost its right, those between
# neither (CSS 2.2 §9.10)
splitspans(frags: array of ref Frag, logs: array of (int, int), v: array of ref Vis): array of ref Frag
{
	n := len v;
	# what is on the line, left to right
	ord := array[n] of ref Vis;
	ord[0:] = v;
	for(i := 1; i < n; i++)
		for(j := i; j > 0 && ord[j].x < ord[j-1].x; j--)
			(ord[j], ord[j-1]) = (ord[j-1], ord[j]);
	out: list of ref Frag;
	for(i = 0; i < len frags; i++) {
		f := frags[i];
		out = f :: out;
		if(f.kind != Fspan || !paintsbox(f.box))
			continue;	# (only what is drawn shows where the pieces are)
		(lx, lw) := logs[i];
		# its own: its edges, its content, and the edges of boxes in it
		mine := array[n] of int;
		mn := 1 << 30;
		mx := -(1 << 30);
		for(k := 0; k < n; k++) {
			e := ord[k];
			mine[k] = e.w > 0 && (e.frag == f || e.logx >= lx && e.logx + e.w <= lx + lw &&
				(e.edge == 0 || inbox(e.frag.box, f.box)));
			if(mine[k]) {
				mn = min(mn, e.x);
				mx = max(mx, e.x + e.w);
			}
		}
		pieces: list of (int, int);	# (left, right) of each run, right to left
		inrun := 0;
		split := 0;
		for(k = 0; k < n; k++) {
			e := ord[k];
			if(e.w <= 0 || e.x < mn || e.x + e.w > mx)
				continue;
			if(!mine[k]) {
				if(inrun)
					split = 1;
				inrun = 0;
				continue;
			}
			r := e.x + e.w;
			if(e.edge == 0)
				r = ir(real e.x + e.fx + fragrw(e));	# where its glyphs end, unrounded till now
			if(inrun) {
				(l, nil) := hd pieces;
				pieces = (l, r) :: tl pieces;
			} else
				pieces = (e.x, r) :: pieces;
			inrun = 1;
		}
		if(!split || tl pieces == nil)
			continue;
		lefte := leftedge(f);
		righte := rightedge(f);
		out = tl out;
		ps: list of ref Frag;
		for(pl := pieces; pl != nil; pl = tl pl) {
			(l, r) := hd pl;
			p := ref *f;
			p.x = l;
			p.w = r - l;
			setedges(p, lefte && tl pl == nil, righte && pl == pieces);
			ps = p :: ps;
		}
		for(; ps != nil; ps = tl ps)
			out = hd ps :: out;
	}
	if(len out == len frags)
		return frags;
	a := array[len out] of ref Frag;
	for(k := len out - 1; out != nil; out = tl out)
		a[k--] = hd out;
	return a;
}

# does an inline box draw anything of its own: an edge, a background
paintsbox(b: ref Box): int
{
	return b.ml + b.mr + b.bl + b.br + b.pl + b.pr + b.bt + b.bb > 0 || visible(b.st.bgcolor) || b.st.bg != nil;
}

# give fragment f of its box the left edge, the right, or neither
setedges(f: ref Frag, l, r: int)
{
	if(f.box.st.dirrtl)
		(f.first, f.last) = (r, l);
	else
		(f.first, f.last) = (l, r);
}

# a fragment's width unrounded: a text run's as it was measured
fragrw(e: ref Vis): real
{
	if(e.edge != 0 || e.frag.kind == Fatomic)
		return real e.w;	# a control: as wide as it is, not its box; an atomic inline with its margins
	return fragw(e.frag);
}

fragw(f: ref Frag): real
{
	if(f.kind == Ftext && ir(f.fw) == f.w)
		return f.fw;	# (w changed since, as a split's or a trim's: as it is now)
	return real f.w;
}

isolating(ub: int): int
{
	return ub == Style->UBisolate || ub == Style->UBisolateoverride || ub == Style->UBplaintext;
}

visbefore(a, b: ref Vis): int
{
	# an isolate's closing control before what follows the box, whose
	# place rounded may fall a pixel inside its rounded end (text-overflow-028)
	if(a.edge == 2 && b.edge == 0 && b.logx < a.logx && b.logx >= a.frag.x && !inbox(b.frag.box, a.frag.box))
		return 1;
	if(b.edge == 2 && a.edge == 0 && a.logx < b.logx && a.logx >= b.frag.x && !inbox(a.frag.box, b.frag.box))
		return 0;
	if(a.logx != b.logx)
		return a.logx < b.logx;
	# at the same place: a closing control, then an opening one, then content
	return visrank(a) < visrank(b);
}

visrank(e: ref Vis): int
{
	case e.edge {
	2 =>	return 0;
	1 =>	return 1;
	}
	return 2;
}

# the inline box edges whose logical place lies within [a, b]
edgesin(frags: array of ref Frag, a, b: int): int
{
	w := 0;
	for(i := 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind != Fspan)
			continue;
		k := f.box;
		# its start edge at its logical start, its end edge at its end:
		# a right-to-left box's start is its right side (flat)
		(sw, ew) := (k.ml + k.bl + k.pl, k.mr + k.br + k.pr);
		if(k.st.dirrtl)
			(sw, ew) = (ew, sw);
		if(f.first && (e := sw) > 0 && 2*f.x + e >= 2*a && 2*f.x + e <= 2*b)
			w += e;
		if(f.last && (e = ew) > 0 && 2*(f.x + f.w) - e >= 2*a && 2*(f.x + f.w) - e <= 2*b)
			w += e;
	}
	return w;
}

# Which physical edges an inline box's fragment carries: the box's
# start edge is on its first fragment and its end edge on its last,
# and in a right-to-left box the start is the right (Writing Modes
# §2.2); the sides themselves (left border, right padding) stay put.
leftedge(f: ref Frag): int
{
	if(f.box.st.dirrtl)
		return f.last;
	return f.first;
}

rightedge(f: ref Frag): int
{
	if(f.box.st.dirrtl)
		return f.first;
	return f.last;
}

append(v: array of ref Vis, e: ref Vis): array of ref Vis
{
	a := array[len v + 1] of ref Vis;
	a[0:] = v;
	a[len v] = e;
	return a;
}

# was content e within the inline box fragment f, before anything moved?
oldin(e: ref Vis, f: ref Frag): int
{
	return e.w > 0 && e.logx >= f.x && e.logx + e.w <= f.x + f.w;	# a collapsed space is nowhere
}

# a line's frags with each word cut into its characters, and where each
# character or atomic inline began, in order: the places inter-character
# justification spreads (a hanging space or one of no width is none)
zwchar(c: int): int
{
	return c >= 16r200b && c <= 16r200f || c >= 16r202a && c <= 16r202e || c >= 16r2060 && c <= 16r2069 || c == 16rfeff;
}

# a line of ideographs and kana alone, no space in it: text-justify:
# auto spreads it between its characters, as Blink does
# (text-align-last-justify-br)
cjkline(frags: array of ref Frag, hanging: list of ref Frag): int
{
	n := 0;
	for(i := 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind == Fatomic)
			return 0;
		if(f.kind != Ftext || ishanging(f, hanging))
			continue;
		t := f.text;
		for(k := 0; k < len t; k++) {
			c := t[k];
			if(zwchar(c))
				continue;
			if(!(c >= 16r3040 && c <= 16r30ff || c >= 16r3400 && c <= 16r4dbf || c >= 16r4e00 && c <= 16r9fff || c >= 16rf900 && c <= 16rfaff || c >= 16r20000 && c <= 16r3ffff))
				return 0;
			n++;
		}
	}
	return n > 1;
}

charsplit(frags: array of ref Frag, hanging: list of ref Frag): (array of ref Frag, array of int)
{
	l: list of ref Frag;
	pl: list of int;
	prevatomic := 0;
	for(i := 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind == Fatomic || f.kind == Ftext && f.w > 0 && f.text != "" && !ishanging(f, hanging))
			;
		else {
			l = f :: l;
			continue;
		}
		if(f.kind != Ftext || len f.text == 1 || f.face == nil || f.tls != 0 || f.box.st.letterspacing != 0.0) {
			l = f :: l;
			if(f.kind != Fatomic || !prevatomic)	# two atomic inlines together are not spread apart, as Blink has it (text-justify-inter-character-atomic-inline)
				pl = f.x :: pl;
			prevatomic = f.kind == Fatomic;
			continue;
		}
		prevatomic = 0;
		t := f.text;
		px := 0;
		s0 := 0;
		te := len t;
		while(te > 1 && zwchar(t[te-1]))
			te--;	# (those at the end go with the last)
		for(k := 0; k < te; k++) {
			if(k < te - 1 && zwchar(t[k]))
				continue;	# a bidi control or zero-width character goes with the one after it: no gap of its own (text-align-justify-bidi-control)
			if(k < te - 1 && clusterend(t, s0) > k + 1)
				continue;	# a grapheme cluster is not cut: a vowel sign stays with its consonant (letter-spacing-ligatures-003)
			nx := ir(f.face.width(t[0:k+1]));
			e := k + 1;
			if(k == te - 1)
				(nx, e) = (f.w, len t);
			g := ref *f;
			g.text = t[s0:e];
			g.x = f.x + px;
			if(s0 > 0)
				g.fx = f.fx + f.face.width(t[0:s0]) - real px;
			s0 = k + 1;
			g.w = nx - px;
			g.fw = real g.w;
			l = g :: l;
			pl = g.x :: pl;
			px = nx;
		}
	}
	a := array[len l] of ref Frag;
	for(i = len a - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	p := array[len pl] of int;
	for(i = len p - 1; i >= 0; i--) {
		p[i] = hd pl;
		pl = tl pl;
	}
	return (a, p);
}

# a space justification widens: a word separator (CSS Text 3 §7.3:
# the space, no-break space, Ethiopic word space, the Aegean, Ugaritic
# and Phoenician word separators; text-justify-word-separators) not
# hanging, under no text-justify: none of its own (text-justify-006)
jspace(f: ref Frag, hanging: list of ref Frag): int
{
	if(f.kind != Ftext || f.w <= 0 || len f.text != 1 || ishanging(f, hanging))
		return 0;
	case f.text[0] {
	' ' or 16rA0 or 16r1361 or 16r10100 or 16r10101 or 16r1039F or 16r1091F =>
		;
	* =>
		return 0;
	}
	return f.box == nil || f.box.st.textjustify != 1;
}

ishanging(f: ref Frag, l: list of ref Frag): int
{
	for(; l != nil; l = tl l)
		if(hd l == f)
			return 1;
	return 0;
}

isblankrun(s: string): int
{
	for(i := 0; i < len s; i++)
		if(!isspace(s[i]))
			return 0;
	return 1;
}

# a right-to-left run is drawn with its characters reversed, each
# mirrored where Unicode says (brackets)
# a right-to-left run's text as drawn: still in logical order (the
# font draws it from the right, shaped as written), brackets mirrored
visual(f: ref Frag): string
{
	if(f.level % 2 == 0 || bidi == nil)
		return f.text;
	if(revltr(f.text))
		return reversed(f.text);	# drawn left to right (revltr)
	s := f.text;
	r := "";
	for(i := 0; i < len s; i++)
		r[len r] = bidi->mirror(s[i]);
	return r;
}

# quirks mode: the html element fills the viewport, and the body the
# html element's content box, each less its margins (Quirks §3.6,
# §3.7); the border-box height it is at least, or -1
rootshell: ref Box;	# the root being laid out (a vertical root's shell)

quirkfill(l: ref L, b: ref Box, cbh: int): int
{
	if(curdoc == nil || curdoc.quirks != 1 || b.kind != Kblock && b.kind != Kflex && b.kind != Kgrid || b.inl ||
	   b.st.height.kind != Style->Lauto)
		return -1;
	vh := l.vh;
	if(b.st.xposed)
		vh = l.vw;	# a vertical root's block size is the viewport's width (html-fills-viewport-quirk-vertical)
	if(istag(b, Dom->Thtml)) {
		if(rootshell != nil && rootshell.orth == b)
			return vh - rootshell.ml - rootshell.mr;	# (its margins its shell's)
		return vh - b.mt - b.mb;
	}
	p := b.parent;
	if(!istag(b, Dom->Tbody) || p == nil || !istag(p, Dom->Thtml) || isabs(b) || isfloat(b) || b.inl)
		return -1;
	ph: int;
	if(p.st.height.kind == Style->Lauto && rootshell != nil && rootshell.orth == p)
		ph = vh - rootshell.ml - rootshell.mr;
	else if(p.st.height.kind == Style->Lauto)
		ph = vh - p.mt - p.mb;
	else if((ph = spech(p, p.st.height, vh)) < 0)
		return -1;
	return ph - vextra(p) - b.mt - b.mb;
}

# whether a line holds no text but collapsed white space and no atomic box
emptyline(frags: array of ref Frag): int
{
	for(i := 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind == Ftext && f.w > 0 && !blanks(f.text) || f.kind == Fatomic)
			return 0;
	}
	return 1;
}

# whether a run of text is white space alone
blanks(t: string): int
{
	for(i := 0; i < len t; i++)
		if(t[i] != ' ' && t[i] != '\t' && t[i] != '\n' && t[i] != '\r' && t[i] != '\f')
			return 0;
	return 1;
}

# whether text on the line is directly in box k, not in a box within it
# (white space alone, the quirk's collapsed white space, is not text)
directtext(frags: array of ref Frag, k: ref Box): int
{
	for(i := 0; i < len frags; i++) {
		f := frags[i];
		if(f.kind == Ftext && f.w > 0 && f.box != nil && f.box.parent == k && !blanks(f.text))
			return 1;
	}
	return 0;
}

# whether an inline box has a border, padding or margin above or below
vedged(k: ref Box): int
{
	return k.bt != 0 || k.pt != 0 || k.mt != 0 || k.bb != 0 || k.pb != 0 || k.mb != 0;
}

# A fragment's ascent and descent around its baseline, half-leading
# included; how far its baseline is shifted down from the line's; and
# whether it is aligned to the line box instead (VAtop, VAbottom).
#
# The shift is the vertical-align of the inline box the fragment is
# (or, for a text run, is in), plus that of every inline box enclosing
# it up to the block b, each relative to its parent (CSS 2.2 §10.8.1):
# the glyphs of <sup> move with it.  A box aligned to the line box
# ends the walk; what it holds is shifted with respect to it.
# the extents of aligned subtrees, by their box
extend(l: list of (ref Box, real, real), k: ref Box, a, d: real): list of (ref Box, real, real)
{
	r: list of (ref Box, real, real);
	found := 0;
	for(; l != nil; l = tl l) {
		(kb, ka, kd) := hd l;
		if(kb == k) {
			found = 1;
			if(a > ka)
				ka = a;
			if(d > kd)
				kd = d;
		}
		r = (kb, ka, kd) :: r;
	}
	if(!found)
		r = (k, a, d) :: r;
	return r;
}

isin(k: ref Box, l: list of ref Box): int
{
	for(; l != nil; l = tl l)
		if(hd l == k)
			return 1;
	return 0;
}

extent(l: list of (ref Box, real, real), k: ref Box): (real, real)
{
	for(; l != nil; l = tl l) {
		(kb, ka, kd) := hd l;
		if(kb == k)
			return (ka, kd);
	}
	return (0.0, 0.0);
}

# the fifth value is the top- or bottom-aligned inline box the fragment
# is in (or is), with shift then relative to that box's baseline
Fm: type (real, real, real, int, ref Box);	# fragmetrics': above, below, shift, vertical-align, anchor

fragmetrics(f: ref Frag, b: ref Box, sf: ref Typeface): (real, real, real, int, ref Box)
{
	st := f.box.st;
	a, d: real;
	centred := 0;
	case f.kind {
	Ftext or Fspan =>
		fc := f.face;
		if(fc == nil)
			fc = face(st);
		lh := lineheight(st, fc);
		(a, d) = leading(lh, fc.ascent, fc.descent);
		if(st.lineheight.kind != Style->Lnum && st.lineheight.kind != Style->Lpx && fc.parts != nil && f.kind == Ftext) {
			# line-height: normal: the fonts its glyphs come from, each
			# with its own (CSS 2.2 §10.8.1, as Blink has it; line-height-205)
			for(fl := usedfaces(fc, f.text); fl != nil; fl = tl fl) {
				nf := hd fl;
				(na, nd) := leading(nf.normal, nf.ascent, nf.descent);
				if(na > a)
					a = na;
				if(nd > d)
					d = nd;
			}
		}
		c := central(b, fc);
		(a, d) = (a - c, d + c);
		if(f.kind == Ftext && f.box.kind == Kmarker && f.box.img != nil && real f.box.ih > a)
			a = real f.box.ih;	# an image marker stands on the baseline
	Fatomic =>
		k := f.box;
		a = real (k.base);
		d = real (k.mt + k.h + k.mb - k.base);
		if(k.base == k.mt + k.h + k.mb && k.orth == nil && central(b, sf) != 0.0) {
			# none of its own: its central baseline is its middle, on
			# the line's (intrinsic-percent-replaced-011-ref)
			a = d = real (k.mt + k.h + k.mb) / 2.0;
			centred = 1;
		}
	}
	k := f.box;
	if(f.kind == Ftext && k.kind == Ktext)
		k = k.parent;	# a text run aligns as its inline box does
	shift := 0.0;
	va := Style->VAbaseline;
	anchor: ref Box;
	ka := a;
	kd := d;
	for(; k != nil && k != b; k = k.parent) {
		if(k != f.box && k.kind != Kinline)
			break;
		kva := k.st.valign;
		if(kva == Style->VAtop || kva == Style->VAbottom) {
			va = kva;
			if(turnedlines(b))
				va = Style->VAtop + Style->VAbottom - kva;	# (laid out as vertical-rl and turned over: line-over stays on the right)
			anchor = k;
			break;
		}
		pf := sf;
		if(k.parent != nil && k.parent != b)
			pf = face(k.parent.st);
		shift += vshift(k.st, kva, ka, kd, pf);
		if(k.parent != nil && k.parent != b && k.parent.kind == Kinline)
			(ka, kd) = boxmetrics(k.parent);
	}
	if(turnedlines(b)) {
		# vertical-lr's lines are laid out as vertical-rl's and turned
		# over, the glyphs moved, not turned: their ascent is where
		# their descent was, and a shift goes the other way, so that
		# turned over the baselines meet (grid-self-baseline-horiz-006-ref)
		if(f.kind != Fatomic)
			(a, d) = (d, a);
		else if(f.box.orth != nil && !vert(f.box.orth.st.wmode)) {
			# a horizontal box's baseline is synthesized at its
			# line-under edge, its left (from the top here, the
			# left until turned over)
			a = real f.box.mt;
			d = real (f.box.h + f.box.mb);
		} else if(f.box.base == f.box.mt + f.box.h + f.box.mb && !centred) {
			# one with no line box: its under margin edge, the
			# left (stretch-obeys-min-max-002)
			a = 0.0;
			d = real f.box.base;
		}
		shift = -shift;
	}
	return (a, d, shift, va, anchor);
}

# an inline box's ascent and descent around its baseline, half-leading included
boxmetrics(k: ref Box): (real, real)
{
	fc := face(k.st);
	lh := lineheight(k.st, fc);
	return leading(lh, fc.ascent, fc.descent);
}

# the extent above and below the baseline of a line height lh for a
# font of ascent a and descent d: the leading split between them, the
# half above in whole pixels, floored, the rest below, as Blink's
# CalculateLeadingSpace (a 16px Times line of 18px has its baseline
# 14px down, not 14.5: Bash's manual's text a pixel low against Chromium)
leading(lh, a, d: real): (real, real)
{
	# the font's ascent and descent in whole pixels, as Blink's
	# SimpleFontData rounds them
	(a, d) = (real ir(a), real ir(d));
	l := real ir((lh - a - d) * 64.0) / 64.0;	# in Blink's LayoutUnits: 1.5875cm's -0.00001 is none
	la := math->floor(l / 2.0);
	return (a + la, d + l - la);
}

# how far a box with ascent a and descent d is shifted down from its
# parent's baseline, by its vertical-align; parent is the parent's face
vshift(st: ref St, va: int, a, d: real, parent: ref Typeface): real
{
	case va {
	Style->VAsub =>
		return parent.size * 0.2;
	Style->VAsuper =>
		return -parent.size * 0.35;
	Style->VAmiddle =>
		# the middle of the box at half the parent's x-height
		return (a - d)/2.0 - parent.xheight()/2.0;
	Style->VAtexttop =>
		return a - parent.ascent;
	Style->VAtextbottom =>
		return parent.descent - d;
	Style->VAlen =>
		return -st.valignlen.px;
	}
	return 0.0;
}

# Lay out an atomic inline (inline-block, inline replaced, inline flex...).
layatomic(l: ref L, k: ref Box, cbw, cbh: int)
{
	# its baseline is read from its insides (measuring)
	outerm := measuring;
	measuring = 0;
	{
		layatomic1(l, k, cbw, cbh);
	} exception e {
	"*" =>
		measuring = outerm;
		raise e;
	}
	measuring = outerm;
}

layatomic1(l: ref L, k: ref Box, cbw, cbh: int)
{
	edges(k, cbw);
	w := specw(k, k.st.width, cbw);
	wauto := w < 0;
	if(w < 0 && k.st.aspect > 0.0 && k.kind != Kreplaced && (sh := spech(k, k.st.height, cbh)) >= 0)
		w = transferred(k, clamph(k, sh, cbh));	# as a float's (floatwidth)
	if(w < 0) {
		if(k.kind == Kreplaced) {
			(rw, nil) := replacedsize(k, cbw, cbh);	# a percentage height transfers to the width
			w = rw + hextra(k);
		} else {
			opcth := pcth;
			pcth = cbh;	# what its percentage height sees (intrinsic-percent-replaced-010)
			(mn, mx) := intrinsic(k);
			pcth = opcth;
			if(k.kind == Ktable && k.st.width.kind == Style->Lauto && (tx := tablepctmax(k) + mgs(k)) > mx)
				mx = tx;	# an inline table's percentage columns (percent-width-cell-dynamic)
			w = fit(mn, mx, cbw) - mgs(k);
		}
	}
	if(wauto)
		w = transferw(k, w, cbh);	# min/max-height bound an auto width through the ratio (row-auto-repeat-auto-006)
	k.w = clampw(k, w, cbw);
	if(k.st.ml.kind == Style->Lauto)
		k.ml = 0;
	if(k.st.mr.kind == Style->Lauto)
		k.mr = 0;
	layblock(l, k, cbw, cbh, nil, 0, 0);
	# baseline: the last line box's, else the bottom margin edge
	k.base = k.mt + k.h + k.mb;
	if(k.kind == Ktable || k.kind == Kflex || k.kind == Kgrid) {
		# an inline table's is its first row's (CSS 2.2 §10.8.1); a flex
		# or grid container's its first item's (Flexbox §8.5, Grid §10.1)
		(ok, by) := firstbaseline(k);
		if(!ok && k.kind == Ktable)
			(ok, by) = emptyrowbase(k);
		if(ok)
			k.base = k.mt + by;
		else if(k.kind != Ktable && (fi := firstitem(k)) != nil)
			k.base = k.mt + fi.y + fi.h;	# none: its first item's border-box bottom (Flexbox §8.5): Wikipedia's ⋮ button, an icon in an inline-flex label, made its line 3px too tall when taken from the label's own bottom
	} else if(k.kind != Kreplaced && k.st.overflowy == Style->Ovisible) {
		oib := ibase;
		ibase = 1;
		(ok, by) := lastbaseline(k);
		ibase = oib;
		if(ok)
			k.base = k.mt + by;
	} else if(textcontrol(k)) {
		# a text field, button or select: its text's, which is centred
		# in the content box (as painted), as browsers align them
		f := face(k.st);
		ch := k.h - vextra(k);
		k.base = k.mt + k.bt + k.pt + (ch - ir(f.ascent + f.descent)) / 2 + ir(f.ascent);
	}
}

# an input of type submit, reset or button
isbutton(k: ref Box): int
{
	if(k.node == 0 || curdoc == nil || curdoc.nodes[k.node].tag != Dom->Tinput)
		return 0;
	case lower(curdoc.attr(k.node, "type")) {
	"submit" or "reset" or "button" =>
		return 1;
	}
	return 0;
}

# a form control that shows a line of text: a text field, a button, a select
textcontrol(k: ref Box): int
{
	if(k.kind != Kreplaced || k.node == 0 || curdoc == nil)
		return 0;
	case curdoc.nodes[k.node].tag {
	Dom->Tselect =>
		return 1;
	Dom->Tinput =>
		case lower(curdoc.attr(k.node, "type")) {
		"checkbox" or "radio" or "image" or "range" or "color" or "hidden" or "file" =>
			return 0;
		}
		return 1;
	}
	return 0;
}

# a flex or grid container's first item in the flow, in its order
firstitem(b: ref Box): ref Box
{
	for(i := 0; i < len b.kids; i++)
		if(!isoof(b.kids[i]))
			return b.kids[i];
	return nil;
}

firstbaseline(b: ref Box): (int, int)
{
	if(mcon(b))
		return mcbaseline(b, mcof(b), 0);
	if(b.lines != nil && len b.lines > 0)
		return (1, b.lines[0].base);
	if(islanes(b) && lanesdown(b))
		return lanesbase(b, 0);
	if(b.kind == Kflex && b.st.flexdir < 2 && (k := flexbaseitem(b)) != nil) {
		# a row flex container's is that of an item of its first line
		# aligned by baselines, when there is one (Flexbox §8.5)
		(ok, by) := firstbaseline(k);
		if(!ok)
			by = synthbase(k);
		return (1, k.y + by);
	}
	if(b.kind == Kflex && b.st.flexdir >= 2 && b.st.flexwrap == 2) {
		# a wrap-reverse column's from the first item of the line at
		# its cross start, its last (flexbox-baseline-multi-line-vert-002)
		ck: ref Box;
		py := 0;
		crev := b.st.flexdir == 3;
		for(i := 0; i < len b.kids; i++) {
			k := b.kids[i];
			if(isoof(k))
				continue;
			if(ck == nil || (crev && k.y > py || !crev && k.y < py))
				ck = k;
			py = k.y;
		}
		if(ck != nil) {
			(ok, by) := firstbaseline(ck);
			if(!ok)
				by = synthbase(ck);
			return (1, ck.y + by);
		}
	}
	if(b.kind == Kgrid && (gk := b.gbase) != nil) {
		(ok, by) := firstbaseline(gk);
		if(!ok)
			by = synthbase(gk);
		return (1, gk.y + by);
	}
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.inl || k.st.display == Style->Dtablecaption || isoof(k))
			continue;	# (an absolutely positioned or floated box gives none: nor did it here when it was not laid out yet)
		if(i == 0 && istag(k, Dom->Tlegend) && istag(b, Dom->Tfieldset))
			continue;	# a fieldset's from its content, not its legend (fieldset-baseline-alignment)
		(ok, by) := firstbaseline(k);
		if(ok)
			return (1, k.y + by);
	}
	return (0, 0);
}

# a table whose first row has no line box: the bottom of that row's
# first cell's content box (CSS 2.2 §17.5.3)

# A box of fixed width and margins beside floats: whether its border box
# fits between them where its margins put it, the floats taking up the
# margins they reach into.  The end margin is over-constrained (CSS 2.2
# §10.3.3), so the container's edge does not take it
# (new-fc-beside-float-with-margin).
absorbfits(k: ref Box, lx, rx, cx, cw: int, rtl: int): int
{
	if(rtl)
		return lx + k.w <= min(rx, cx + cw - k.mr);
	return max(lx, cx + k.ml) + k.w <= rx;
}

emptyrowbase(b: ref Box): (int, int)
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.kind == Krow) {
			for(j := 0; j < len k.kids; j++) {
				c := k.kids[j];
				if(c.kind == Kcell)
					return (1, k.y + c.y + c.h - c.pb - c.bb);
			}
			return (0, 0);
		}
		if(isrowgroup(k) && len k.kids > 0) {
			(ok, by) := emptyrowbase(k);
			if(ok)
				return (1, k.y + by);
		}
	}
	return (0, 0);
}

ibase: int;	# lastbaseline finding an inline-block's

lastbaseline(b: ref Box): (int, int)
{
	if(mcon(b))
		return mcbaseline(b, mcof(b), 1);
	if(b.lines != nil && len b.lines > 0)
		return (1, b.lines[len b.lines - 1].base);
	if(islanes(b) && lanesdown(b))
		return lanesbase(b, 1);
	for(i := len b.kids - 1; i >= 0; i--) {
		k := b.kids[i];
		if(k.inl || isoof(k))
			continue;
		# an inline-block's from a scroll container in it is that
		# container's bottom margin edge, whatever lines it has
		# (baseline-block-with-overflow-001)
		if(ibase && k.kind == Kblock && k.st.overflowy != Style->Ovisible)
			return (1, k.y + k.h + k.mb);
		(ok, by) := lastbaseline(k);
		if(ok)
			return (1, k.y + by);
	}
	return (0, 0);
}

# ---- caches ----

# Keyed by the style itself.  Its sid only picks the bucket: this
# module's Style instance numbers the anonymous boxes' styles from 1,
# as page.b's numbers the elements', so two styles can share a sid
# and a face found by sid alone was another style's (a ::before line
# took an earlier page's line height).
Nfacecache: con 4096;	# (styles, not faces: Wikipedia has thousands)
faces: array of list of (ref St, ref Typeface);
facedoc: ref Doc;	# the document the cached styles belong to

face(st: ref St): ref Typeface
{
	h := st.sid % Nfacecache;
	if(h < 0)
		h = -h;
	for(l := faces[h]; l != nil; l = tl l)
		if((hd l).t0 == st)
			return (hd l).t1;
	fstyle := 0;
	case st.fontstyle {
	Style->FSitalic =>	fstyle = 1;
	Style->FSoblique =>	fstyle = 2;
	}
	fv := st.fontvars;
	if(st.noopsz)
		fv = ("opsz", -1.0) :: fv;	# font-optical-sizing: none: the axis's default, unless set
	f := fonts->facevar(st.family, st.weight, fstyle, st.slant, st.stretch, st.fontsize, fv, st.synth);
	if(f != nil && st.fsadjkind >= 0)
		f = fonts->sizeadjust(f, st.fsadjkind, st.fsadj);	# (em units keep the computed size)
	if(f != nil && (st.nokern || st.fvlig != nil || st.fvcaps != nil || st.fvnum != nil ||
	   st.fvea != nil || st.fvpos != nil || st.fvalt != nil || st.ffs != nil || st.langover != nil || spaced(st) || vertupright(st)))
		f = fonts->features(f, fontfeats(st), st.nokern, st.langover);
	faces[h] = (st, f) :: faces[h];
	return f;
}

# The OpenType features a style sets (Fonts 4 §7.2): font-variant's,
# then font-feature-settings', a later setting of a tag winning
fontfeats(st: ref St): list of (string, int)
{
	r: list of (string, int);
	# letters spaced apart, by letter-spacing or justification between
	# them, are not joined by the optional ligatures (Text 3 §8.2, §7.3);
	# font-feature-settings may still turn one on
	if(spaced(st))
		r = ("calt", 0) :: ("hlig", 0) :: ("dlig", 0) :: ("clig", 0) :: ("liga", 0) :: nil;
	if(vertupright(st))
		r = ("vert", 1) :: r;	# upright in a vertical line: the font's vertical forms (Writing Modes 4 §7.1; font-default-04)
	for(g := st.fvlig :: st.fvcaps :: st.fvnum :: st.fvea :: st.fvpos :: altfeats(st) :: nil; g != nil; g = tl g)
		for(l := hd g; l != nil; l = tl l)
			if(!spaced(st) || !optlig((hd l).t0))
				r = hd l :: r;
	for(fl := st.ffs; fl != nil; fl = tl fl)
		r = hd fl :: r;
	o: list of (string, int);
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

vertupright(st: ref St): int
{
	return vert(st.wmode) && st.torient == 1;
}

spaced(st: ref St): int
{
	return st.letterspacing != 0.0 || st.textjustify == 3 && (st.align == Style->Ajustify || st.alignlast == Style->Ajustify);
}

optlig(t: string): int
{
	return t == "liga" || t == "clig" || t == "dlig" || t == "hlig" || t == "calt";
}

# font-variant-alternates' functions, through the values
# @font-feature-values gives their names for the style's families
# (Fonts 4 §6.8); a name none defines sets nothing
altfeats(st: ref St): list of (string, int)
{
	r: list of (string, int);
	for(l := st.fvalt; l != nil; l = tl l) {
		(fun, name) := hd l;
		if(fun == "historical-forms") {
			r = ("hist", 1) :: r;
			continue;
		}
		v: array of int;
		for(fl := st.family; fl != nil && v == nil; fl = tl fl)
			v = fonts->featurevalues(hd fl, fun, name);
		if(len v == 0)
			continue;
		case fun {
		"stylistic" =>
			r = ("salt", v[0]) :: r;
		"swash" =>
			r = ("cswh", v[0]) :: ("swsh", v[0]) :: r;
		"ornaments" =>
			r = ("ornm", v[0]) :: r;
		"annotation" =>
			r = ("nalt", v[0]) :: r;
		"styleset" =>
			for(i := 0; i < len v; i++)
				if(v[i] >= 1 && v[i] <= 20)
					r = (sys->sprint("ss%02d", v[i]), 1) :: r;
		"character-variant" =>
			if(v[0] >= 1 && v[0] <= 99) {
				n := 1;
				if(len v > 1)
					n = v[1];
				r = (sys->sprint("cv%02d", v[0]), n) :: r;
			}
		}
	}
	o: list of (string, int);
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

# ---- painting (CSS 2.2 Appendix E, simplified to tree order) ----

Ncolors: con 256;
colors: array of list of (int, ref Image);

# An image of one colour, for filling.  Colours with alpha become
# premultiplied, as draw(3) composites.
colorimg(c: int): ref Image
{
	h := (c ^ (c >> 13)) & (Ncolors-1);
	if(h < 0)
		h = -h;
	for(l := colors[h]; l != nil; l = tl l)
		if((hd l).t0 == c)
			return (hd l).t1;
	a := c & 255;
	pc := c;
	if(a != 255) {
		r := (((c >> 24) & 255) * a + 127) / 255;	# rounded, as Chromium's (hsla-clamp-negative-saturation)
		g := (((c >> 16) & 255) * a + 127) / 255;
		b := (((c >> 8) & 255) * a + 127) / 255;
		pc = (r << 24) | (g << 16) | (b << 8) | a;
	}
	img := display.newimage(Rect((0, 0), (1, 1)), Draw->RGBA32, 1, pc);
	colors[h] = (c, img) :: colors[h];
	return img;
}

visible(c: int): int
{
	return (c & 255) != 0;
}

# b is the box of an HTML element with this tag
# The quirk's flags for the next layblock: its box is the first (last)
# in-flow child of a body or cell, or of a box whose margins collapse
# with one's.  layblock1 takes them and clears them.
quirktop := 0;
quirkbot := 0;

# the percentage height calculation quirk (Quirks §3.5): an auto-height
# block passes its containing block's height to the percentage heights
# inside it, but not a cell's, a flex item's or a grid item's child
quirkpass(b: ref Box): int
{
	return curdoc != nil && curdoc.quirks == 1 && b.kind == Kblock && b.st.height.kind == Style->Lauto &&
		!(b.parent != nil && (b.parent.kind == Kcell || b.parent.kind == Kflex || b.parent.kind == Kgrid));
}

# quirks mode: an HTML table takes no decoration from outside it (Quirks
# §3.11, the text decoration doesn't propagate into tables quirk)
quirktable(b: ref Box): int
{
	return curdoc != nil && curdoc.quirks == 1 && istag(b, Dom->Ttable);
}

quirkcontainer(b: ref Box): int
{
	if(curdoc == nil || curdoc.quirks != 1)
		return 0;
	return istag(b, Dom->Tbody) || istag(b, Dom->Ttd) || istag(b, Dom->Tth);
}

# a margin of the UA's on an element whose margin is quirky (HTML
# §15.3.3): side 1 top, 2 bottom
quirkymargin(b: ref Box, side: int): int
{
	if(!(b.st.uamargin & side) || b.node <= 0 || curdoc == nil || b.node >= curdoc.n)
		return 0;
	nd := curdoc.nodes[b.node];
	if(nd.ns != Dom->HTML)
		return 0;
	case nd.name {
	"blockquote" or "dir" or "dl" or "h1" or "h2" or "h3" or "h4" or "h5" or "h6" or
	"listing" or "menu" or "ol" or "p" or "plaintext" or "pre" or "ul" or "xmp" =>
		return 1;
	}
	return 0;
}

istag(b: ref Box, tag: int): int
{
	# curdoc is the module's: a frame's document built since can be in
	# it, and a node of the page's not one of its own
	if(b.node <= 0 || curdoc == nil || b.node >= curdoc.n)
		return 0;
	nd := curdoc.nodes[b.node];
	return nd != nil && nd.tag == tag && nd.ns == Dom->HTML;
}

# the document whose boxes root's are, for what reads it (istag), as lay
# and paint set it: entry points that walk a tree set it too (a page
# with a frame had the frame's, and a click on the page, or its height
# asked, dereferenced the frame's nil nodes: Xenith stopped)
setdoc(root: ref Box)
{
	if(root != nil && root.doc != nil)
		curdoc = root.doc;
}

hasimage(st: ref St): int
{
	for(i := 0; i < len st.bg; i++)
		if(st.bg[i].img != nil)
			return 1;
	return 0;
}

# How far the page scrolls: the root's margin box, or further where its
# content overflows it (Overflow 3 §2.2, scrollable overflow), as it
# does when html and body are height: 100%.
height(root: ref Box): int
{
	if(root == hroot && laygen == hgen)
		return hval;
	setdoc(root);
	h := root.y + root.h + root.mb;
	if((e := overflowbottom(root, 0)) > h)
		h = e;
	(hroot, hgen, hval) = (root, laygen, h);
	return h;
}

hroot: ref Box;	# the last answer, until the next lay()
hgen := -1;
hval := 0;

# Whether the page has a box that stays where it is in the window as
# the page scrolls: one fixed, or one sticky that sticks (stickies()).
# What paints the page a strip at a time must paint all it shows then:
# such a box is painted where the window is, not where the strip is.
pinned(root: ref Box): int
{
	if(root == proot && laygen == pgen)
		return pval;
	(proot, pgen, pval) = (root, laygen, haspinned(root));
	return pval;
}

proot: ref Box;
pgen := -1;
pval := 0;

haspinned(b: ref Box): int
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		st := k.st;
		if(st.position == Style->Pfixed ||
		   st.position == Style->Psticky && !k.inl && st.top.kind != Style->Lauto)
			return 1;
		if(haspinned(k))
			return 1;
	}
	for(i = 0; i < len b.lines; i++)
		for(j := 0; j < len b.lines[i].frags; j++)
			if((f := b.lines[i].frags[j]).kind == Fatomic && f.box != nil && haspinned(f.box))
				return 1;
	return 0;
}

# The bottom of b's border box, or of its descendants' if they reach
# further and b does not clip them; oy is the y of b's parent's border box.
overflowbottom(b: ref Box, oy: int): int
{
	if(b.st.position == Style->Pfixed)
		return 0;	# placed in the viewport: scrolling does not reach it
	y := oy + b.y;
	m := y + b.h;
	r := Rect((0, y), (b.w, m));
	if(innerclip(b, r, noclip).max.y != noclip.max.y)
		return m;
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k) || k.kind == Ktext)
			continue;	# from the pos list of its containing block
		e: int;
		if(k.kind == Kinline)
			e = inlinefloatsbottom(k, y);
		else if(k.inl)
			continue;	# in the line boxes
		else
			e = overflowbottom(k, y);
		if(e > m)
			m = e;
	}
	for(pl := b.pos; pl != nil; pl = tl pl)
		if((e := overflowbottom(hd pl, y)) > m)
			m = e;
	for(i = 0; i < len b.lines; i++) {
		ln := b.lines[i];
		if(y + ln.y + ln.h > m)
			m = y + ln.y + ln.h;
		for(j := 0; j < len ln.frags; j++)
			if(ln.frags[j].kind == Fatomic && (e := overflowbottom(ln.frags[j].box, y)) > m)
				m = e;
	}
	return m;
}

# floats inside an inline box are placed in its block (y)
inlinefloatsbottom(b: ref Box, y: int): int
{
	m := 0;
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		e := 0;
		if(k.kind == Kinline)
			e = inlinefloatsbottom(k, y);
		else if(isfloat(k) && !isabs(k))
			e = overflowbottom(k, y);
		if(e > m)
			m = e;
	}
	return m;
}

viewport: Rect;	# being painted: what background-attachment: fixed is relative to
# the body's box among the root's, inside anonymous blocks when it is
# inline (background-color-body-propagation-003)
canvasbody(b: ref Box): ref Box
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(istag(k, Dom->Tbody))
			return k;
		if(k.node == 0 && (r := canvasbody(k)) != nil)
			return r;
	}
	return nil;
}

oncanvas := 0;	# painting the root's background over the canvas: clipped to the viewport, not the box
scrolled: Point;	# how far the document is scrolled in it; fixed boxes do not move

paint(root: ref Box, dst: ref Image, origin: Point, clip: Rect)
{
	paintfault = 0;
	if(root.doc != nil)
		curdoc = root.doc;
	viewport = clip;
	scrolled = clip.min.sub(origin);
	oclip := dst.clipr;
	dst.clipr = clip;
	# the canvas takes the root's background, or else the body's
	# (Backgrounds 3 §2.11.2; not through paint containment)
	bg := root.st.bgcolor;
	bgbox := root;
	if(!visible(bg) && !hasimage(root.st) && !(root.st.contain & Style->CTpaint) && istag(root, Dom->Thtml)) {
		if((bd := canvasbody(root)) != nil && !(bd.st.contain & Style->CTpaint)) {
			bgbox = bd;
			if(bgbox.orth != nil)
				bgbox = bgbox.orth;	# (a vertical body's own box)
			bg = bgbox.st.bgcolor;
		}
	}
	dst.draw(clip, display.white, nil, (0, 0));
	if(visible(bg))
		dst.draw(clip, colorimg(bg), nil, (0, 0));
	if(bgbox.st.bg != nil) {
		# its images too, positioned as if on the root element whichever
		# box they came from (Backgrounds 3 §2.11.2), shown over the canvas
		r := Rect((origin.x + root.x, origin.y + root.y), (origin.x + root.x + root.w, origin.y + root.y + root.h));
		oncanvas = 1;
		for(i := len bgbox.st.bg - 1; i >= 0; i--)
			if(bgbox.st.bg[i].img != nil)
				paintbg(dst, root, r, bgbox.st.bg[i]);
		oncanvas = 0;
	}
	painted = root;
	# fixed boxes inside a stacking context below the root are its
	# layers, not the root's, though the root is their containing block
	rootorg = origin.add(Point(root.x, root.y));
	claimed = nil;
	claimedabs = nil;
	inlayers = nil;
	ctxclip = noclip;
	claimfixed(root, root);
	stickscroll(scrolled.y);
	{
		paintctx(dst, root, origin, clip, bgbox);
	} exception e {
	"*" =>
		unstick();
		raise e;
	}
	unstick();
	claimed = nil;
	claimedabs = nil;
	painted = nil;
	dst.clipr = oclip;
}

# A fixed box's stacking context is its nearest ancestor that makes one
# in the box tree (CSS 2.2 Appendix E), not its containing block's: GitHub's
# hero text is fixed with z-index 0 inside a clip-path, and the page's
# frame scrolls up over it.  claimed holds those whose context is not
# the root; rootorg is the root's border-box origin, theirs to paint at.
claimed: list of ref Box;
rootorg: Point;

claimfixed(b: ref Box, ctx: ref Box)
{
	claimfixed1(b, ctx, nil);
}

# So too an absolutely positioned box with a stacking context between it
# and its containing block: the context paints it (Appendix E), as it
# does its opacity (position-absolute-under-non-containing-stacking-context).
# owners: each positioned box met so far, its containing block and the
# context the block's content is in.
claimedabs: list of (ref Box, ref Box, ref Box);	# such a box, its containing block, the context

claimfixed1(b: ref Box, ctx: ref Box, owners: list of (ref Box, ref Box, ref Box))
{
	for(pl := b.pos; pl != nil; pl = tl pl)
		owners = (hd pl, b, ctx) :: owners;
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.st.position == Style->Pfixed && ctx != painted)
			claimed = k :: claimed;
		else if(k.st.position == Style->Pabsolute)
			for(ol := owners; ol != nil; ol = tl ol)
				if((hd ol).t0 == k) {
					# (a layer's: opacity and its kin, across a flow that
					# is not transposed or in columns)
					if((hd ol).t2 != ctx && (hd ol).t1 != ctx && ownlayer(ctx.st) && !ctx.st.translated &&
					   ctx.orth == nil && !vert(ctx.st.wmode) && !mcon(ctx) && (hd ol).t1.orth == nil && !vert((hd ol).t1.st.wmode)) {
						claimed = k :: claimed;
						claimedabs = (k, (hd ol).t1, ctx) :: claimedabs;
					}
					break;
				}
		c := ctx;
		if(isctx(k))
			c = k;
		claimfixed1(k, c, owners);
	}
	for(i = 0; i < len b.lines; i++)
		for(j := 0; j < len b.lines[i].frags; j++)
			if((f := b.lines[i].frags[j]).kind == Fatomic && f.box != nil) {
				c := ctx;
				if(isctx(f.box))
					c = f.box;
				claimfixed1(f.box, c, owners);
			}
}

# the containing block of a claimed absolutely positioned box, or nil
claimcb(k: ref Box): ref Box
{
	for(l := claimedabs; l != nil; l = tl l)
		if((hd l).t0 == k)
			return (hd l).t1;
	return nil;
}

# the border-box origin of cb, an ancestor of b whose is at o
cborg(b: ref Box, o: Point, cb: ref Box): Point
{
	for(p := b; p != nil && p != cb; p = p.parent)
		o = o.sub(Point(p.x, p.y));
	return o;
}

# a claimed absolutely positioned box among b's children, its layer
claimabs(b, k: ref Box, o: Point, clip: Rect, acc: list of ref Lyr): list of ref Lyr
{
	if(claimedabs == nil || k.st.position != Style->Pabsolute || (cb := claimcb(k)) == nil)
		return acc;
	return addlayer(k, cborg(b, o, cb), clip, acc);
}

isclaimed(k: ref Box): int
{
	for(l := claimed; l != nil; l = tl l)
		if(hd l == k)
			return 1;
	return 0;
}

# a positioned cell or row of a table whose borders collapse, painted
# as a layer over them: its part of the table's borders again, as
# browsers paint them with the cell (collapsed-border-positioned-tr-td)
layercollapsed(dst: ref Image, b: ref Box, r, clip: Rect)
{
	t := b.parent;
	while(t != nil && t.kind != Ktable)
		t = t.parent;
	if(t == nil || t.tb == nil || t.tb.v == nil || t.st.visibility != Style->Vvisible)
		return;
	w := 0;
	for(i := 0; i < len t.tb.v; i++)
		if(t.tb.v[i].w > w)
			w = t.tb.v[i].w;
	for(i = 0; i < len t.tb.h; i++)
		if(t.tb.h[i].w > w)
			w = t.tb.h[i].w;
	tor := cborg(b, r.min, t);
	oc := dst.clipr;
	dst.clipr = intersect(oc, intersect(clip, r.inset(-w)));
	if(rectok(dst.clipr))
		paintcollapsed(dst, t, Rect(tor, (tor.x + t.w, tor.y + t.h)));
	dst.clipr = oc;
}

# A layer of a stacking context: a positioned box to paint after (or,
# with a negative z-index, before) the context's flow content.
Lyr: adt {
	box:	ref Box;
	o:	Point;		# its parent's border-box origin
	z:	int;
	clip:	Rect;		# what the overflow of the boxes between it and the context allows
	lb:	ref Box;	# a positioned inline box's: the block whose lines it is in (o is that block's origin)
	rc:	list of (ref Box, Rect);	# the rounded overflow clips between it and the context: each box and its border box
};
rcs: list of (ref Box, Rect);	# collecting layers: the rounded overflow clips descended through

NOCLIP: con 1 << 29;
noclip := Rect((-NOCLIP, -NOCLIP), (NOCLIP, NOCLIP));

# Paint b as a stacking context (CSS 2.2 Appendix E, simplified): its
# background and borders, layers with negative z-index, its in-flow
# content, then layers with z-index auto or 0 in tree order, then the
# positive ones.  o is the origin of b's parent's border box.
paintctx(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	st := b.st;
	if(st.opacity == 0.0)
		return;
	if(ownlayer(st) && b.kind != Ktext && b != translucent) {
		layer(dst, b, o, clip, canvasbg);
		return;
	}
	if(st.position == Style->Pfixed) {
		# laid out against the initial containing block; painted
		# against the viewport, whatever its ancestors' overflow clips
		# (but not their clip-path)
		o = o.add(scrolled);
		clip = intersect(viewport, ctxclip);
	}
	if(st.translated) {	# moved as drawn: its place in the flow is unchanged
		if(st.tfs != nil && b != warped) {
			warp(dst, b, o, clip, canvasbg);
			return;
		}
		if(st.tfs == nil)	# warped, its translation is in the matrix: its picture is untransformed
			o = o.add(Point(res(st.tx, b.w), res(st.ty, b.h)));
		intransform++;
	}
	clip = clampclip(b, o, clip);
	r := Rect((o.x + b.x, o.y + b.y), (o.x + b.x + b.w, o.y + b.y + b.h));
	octx := ctxclip;
	if(st.clipinset != nil) {
		# clip-path: inset() clips the box and all in it, fixed boxes too
		ins := st.clipinset;
		cr := Rect((r.min.x + ir(ins[3].resolve(real b.w)), r.min.y + ir(ins[0].resolve(real b.h))),
			(r.max.x - ir(ins[1].resolve(real b.w)), r.max.y - ir(ins[2].resolve(real b.h))));
		clip = intersect(clip, cr);
		ctxclip = intersect(ctxclip, cr);
	}
	# A positioned box with z-index: auto is painted as a layer but is
	# not a stacking context: its positioned descendants are layers of
	# the context it is in, collected there (Appendix E).
	layers: list of ref Lyr;
	ctx := isctx(b);
	if(ctx)
		layers = sortlayers(collectlayers(b, r.min, noclip, nil));
	(ooq, ood) := (outq, outdefer);
	(outq, outdefer) = (nil, 1);
	if(st.visibility == Style->Vvisible && rectok(clip)) {
		# its own background and borders within what clips it too
		# (an overflow-clipping ancestor, its clip property)
		oclip := dst.clipr;
		dst.clipr = intersect(oclip, clip);
		paintself(dst, b, r, canvasbg);
		dst.clipr = oclip;
	}
	inner := innerclip(b, r, clip);
	for(l := layers; l != nil; l = tl l)
		if((hd l).z < 0)
			paintlayer(dst, hd l, layerclip(ctxinner(inner, clip, hd l), hd l), canvasbg);
	clippedcontent(dst, b, r, inner, clip, canvasbg);
	if((b.kind == Kcell || b.kind == Krow) && rectok(clip))
		layercollapsed(dst, b, r, clip);
	for(l = layers; l != nil; l = tl l)
		if((hd l).z >= 0)
			paintlayer(dst, hd l, layerclip(ctxinner(inner, clip, hd l), hd l), canvasbg);
	{
		# the outlines of its flow, over all it paints (Appendix E step
		# 10; z-index-020), as a layer of its own paints them: a positioned
		# box's under the layers its context paints after it
		# (positioned-grid-descendant-containing-block-008)
		q: list of (ref Image, ref Box, Rect, Rect);
		for(; outq != nil; outq = tl outq)
			q = hd outq :: q;
		(outq, outdefer) = (ooq, ood);
		for(; q != nil; q = tl q) {
			(qd, qb, qr, qc) := hd q;
			paintoutline(qd, qb, qr, qc);
		}
	}
	paintoutline(dst, b, r, clip);
	ctxclip = octx;
	if(st.translated)
		intransform--;
}

ctxclip := Rect((-NOCLIP, -NOCLIP), (NOCLIP, NOCLIP));	# what the clip-paths of the boxes being painted allow

# a layer under rounded overflow clips is painted into an image of its
# own and comes through each curve (a positioned box in a card with
# rounded corners and overflow: hidden;
# overflow-clip-margin-visual-box-and-value-with-border-radius)
paintlayer(dst: ref Image, ly: ref Lyr, clip: Rect, canvasbg: ref Box)
{
	if(ly.rc == nil || textmask || !rectok(clip))
		return paintlayer1(dst, ly, clip, canvasbg);
	(lr, ok) := dst.clipr.clip(clip);
	if(!ok || !rectok(lr))
		return;
	img := display.newimage(lr, Draw->RGBA32, 0, Draw->Transparent);
	if(img == nil)
		return paintlayer1(dst, ly, clip, canvasbg);
	paintlayer1(img, ly, clip, canvasbg);
	for(l := ly.rc; l != nil; l = tl l) {
		(rb, rr) := hd l;
		if(tl l == nil) {
			roundeddraw(dst, lr, img, lr.min, roundpath(rb, rr));
			return;
		}
		t := display.newimage(lr, Draw->RGBA32, 0, Draw->Transparent);
		if(t == nil)
			break;
		roundeddraw(t, lr, img, lr.min, roundpath(rb, rr));
		img = t;
	}
	dst.draw(lr, img, nil, lr.min);
}

paintlayer1(dst: ref Image, ly: ref Lyr, clip: Rect, canvasbg: ref Box)
{
	if(ly.lb == nil) {
		paintctx(dst, ly.box, ly.o, clip, canvasbg);
		return;
	}
	# a positioned inline box: its fragments of its block's lines
	g := ly.box;
	if(g.st.opacity == 0.0 || !rectok(clip))
		return;
	(oposonly, ofade) := (posonly, fadeonly);
	(posonly, fadeonly) = (g, nil);
	oclip := dst.clipr;
	dst.clipr = intersect(oclip, clip);
	{
		paintlines1(dst, ly.lb, ly.o, clip, canvasbg);
	} exception e {
	"*" =>
		dst.clipr = oclip;
		(posonly, fadeonly) = (oposonly, ofade);
		raise e;
	}
	dst.clipr = oclip;
	(posonly, fadeonly) = (oposonly, ofade);
}

inlayers: list of ref Box;	# positioned inline boxes painted as layers of their own (this paint)
posonly: ref Box;	# painting lines: only that positioned inline box's

# the nearest relatively positioned or sticky inline box f is in, below b
posof(f: ref Frag, b: ref Box): ref Box
{
	for(p := f.box; p != nil && p != b; p = p.parent)
		if(p.kind == Kinline && (p.st.position == Style->Prelative || p.st.position == Style->Psticky))
			return p;
	return nil;
}

# whether a frag of b's lines is painted in this pass: one in a
# positioned inline box collected as a layer, only in that layer's
posok(f: ref Frag, b: ref Box): int
{
	if(posonly == nil && (inlayers == nil || textmask))
		return 1;	# (a background clipped to the text is clipped to all of it: clip-text-relative-child)
	g := posof(f, b);
	if(posonly != nil)
		return g == posonly;
	return g == nil || !inlist(g, inlayers);
}

# b's content within inner, what clips it.  An overflow clip with
# rounded corners clips to the padding box's curve (Backgrounds 3
# §5.3): the content is painted into a layer that comes through it (a
# card's image under border-radius and overflow: hidden).
clippedcontent(dst: ref Image, b: ref Box, r, inner, clip: Rect, canvasbg: ref Box)
{
	if(!rectok(inner))
		return;
	# (clipped in one axis alone, the clip is not rounded:
	# rounded-overflow-clip-visible)
	if(!inner.eq(clip) && hasradius(b) && !textmask &&
	   (b.st.overflowx == Style->Ovisible) == (b.st.overflowy == Style->Ovisible)) {
		layer := display.newimage(inner, Draw->RGBA32, 0, Draw->Transparent);
		if(layer != nil) {
			layer.clipr = inner;
			paintcontent(layer, b, r, inner, canvasbg);
			roundeddraw(dst, inner, layer, inner.min, roundpath(b, r));
			return;
		}
	}
	oclip := dst.clipr;
	dst.clipr = inner;
	paintcontent(dst, b, r, inner, canvasbg);
	dst.clipr = oclip;
}

# the curve b's overflow clips its content to, its border box being r:
# its padding box's (Backgrounds 3 §5.3), or overflow-clip-margin's edge
roundpath(b: ref Box, r: Rect): ref Path
{
	(rtl, rtr, rbr, rbl) := radii(b);
	pr := Rect((r.min.x + b.bl, r.min.y + b.bt), (r.max.x - b.br, r.max.y - b.bb));
	(rtl, rtr, rbr, rbl) = (innerradius(rtl, b.bl, b.bt), innerradius(rtr, b.br, b.bt), innerradius(rbr, b.br, b.bb), innerradius(rbl, b.bl, b.bb));
	st := b.st;
	if(st.overflowx == Style->Oclip && st.overflowy == Style->Oclip && (st.clipmargin > 0 || st.clipbox != Style->CBpadding)) {
		# overflow-clip-margin's edge: the padding box moved out to
		# the box it names and by the margin, each corner's radius
		# with it as a shadow's spread moves it, a square corner
		# staying square, as Blink has it (Overflow 4 §3.4;
		# overflow-clip-margin-010, -border-radius, -002,
		# overflow-clip-margin-visual-box-and-value-with-border-radius)
		m := st.clipmargin;
		(dl, dt, dr, db) := (m, m, m, m);
		case st.clipbox {
		Style->CBborder =>
			(dl, dt, dr, db) = (m + b.bl, m + b.bt, m + b.br, m + b.bb);
		Style->CBcontent =>
			(dl, dt, dr, db) = (m - b.pl, m - b.pt, m - b.pr, m - b.pb);
		}
		half := min(pr.dx(), pr.dy()) / 2;
		(rtl, rtr, rbr, rbl) = (spreadrad1(rtl, dl, half), spreadrad1(rtr, dr, half), spreadrad1(rbr, dr, half), spreadrad1(rbl, dl, half));
		pr = Rect((pr.min.x - dl, pr.min.y - dt), (pr.max.x + dr, pr.max.y + db));
	}
	return rrect(pr, rtl, rtr, rbr, rbl);
}

intransform := 0;	# painting inside a transformed box: fixed backgrounds attach to it, not the viewport
warped: ref Box;	# the box being painted for its transform (into its own image)

# A box with a transform beyond translation (CSS Transforms 1): painted
# untransformed into an image of its own, which is then mapped onto dst
# through the transform's matrix about the transform-origin, one
# destination pixel at a time from the nearest source pixel.
warp(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	st := b.st;
	r := Rect((o.x + b.x, o.y + b.y), (o.x + b.x + b.w, o.y + b.y + b.h));
	# the matrix, about the origin: M = T(c) · F1 · F2 … · T(-c)
	cx := real r.min.x + st.tox.resolve(real b.w);
	cy := real r.min.y + st.toy.resolve(real b.h);
	m := array[] of {1.0, 0.0, 0.0, 1.0, 0.0, 0.0};	# a b c d e f: x' = a x + c y + e, y' = b x + d y + f
	for(i := 0; i < len st.tfs; i++) {
		t := st.tfs[i];
		f: array of real;
		case t.kind {
		Style->TFtranslate =>
			f = array[] of {1.0, 0.0, 0.0, 1.0, t.x.resolve(real b.w), t.y.resolve(real b.h)};
		Style->TFrotate =>
			(sn, cs) := (math->sin(t.v[0]), math->cos(t.v[0]));
			f = array[] of {cs, sn, -sn, cs, 0.0, 0.0};
		Style->TFscale =>
			f = array[] of {t.v[0], 0.0, 0.0, t.v[1], 0.0, 0.0};
		Style->TFskew =>
			f = array[] of {1.0, math->tan(t.v[1]), math->tan(t.v[0]), 1.0, 0.0, 0.0};
		Style->TFmatrix =>
			f = t.v;
		* =>
			continue;
		}
		m = mmul(m, f);
	}
	m = mmul(array[] of {1.0, 0.0, 0.0, 1.0, cx, cy}, mmul(m, array[] of {1.0, 0.0, 0.0, 1.0, -cx, -cy}));
	det := m[0]*m[3] - m[1]*m[2];
	if(math->fabs(det) < 1e-9)
		return;	# flattened to nothing
	# the box's picture, untransformed
	src := inkbounds(b, r);
	img := display.newimage(src, Draw->RGBA32, 0, Draw->Transparent);
	if(img == nil)
		return;
	outer := warped;
	warped = b;
	intransform++;
	paintctx(img, b, o, src, canvasbg);
	intransform--;
	warped = outer;
	# where it lands: the bounds of the mapped corners
	lo := Point(1 << 29, 1 << 29);
	hi := Point(-(1 << 29), -(1 << 29));
	for(k := 0; k < 4; k++) {
		px := real src.min.x;
		py := real src.min.y;
		if(k & 1)
			px = real src.max.x;
		if(k & 2)
			py = real src.max.y;
		qx := m[0]*px + m[2]*py + m[4];
		qy := m[1]*px + m[3]*py + m[5];
		lo = Point(min(lo.x, int math->floor(qx)), min(lo.y, int math->floor(qy)));
		hi = Point(max(hi.x, int math->ceil(qx)), max(hi.y, int math->ceil(qy)));
	}
	(dr, ok) := Rect(lo, hi).clip(clip);
	if(!ok || !rectok(dr))
		return;
	sw := src.dx();
	sh := src.dy();
	sp := array[sw*sh*4] of byte;
	img.readpixels(src, sp);
	dw := dr.dx();
	dh := dr.dy();
	dp := array[dw*dh*4] of { * => byte 0 };
	# the inverse, for each destination pixel's source
	ia := m[3]/det;
	ib := -m[1]/det;
	ic := -m[2]/det;
	id := m[0]/det;
	ie := -(ia*m[4] + ic*m[5]);
	iff := -(ib*m[4] + id*m[5]);
	for(y := 0; y < dh; y++) {
		dy := real (dr.min.y + y) + 0.5;
		for(x := 0; x < dw; x++) {
			dx := real (dr.min.x + x) + 0.5;
			sx := int math->floor(ia*dx + ic*dy + ie) - src.min.x;
			sy := int math->floor(ib*dx + id*dy + iff) - src.min.y;
			if(sx < 0 || sy < 0 || sx >= sw || sy >= sh)
				continue;
			si := (sy*sw + sx)*4;
			di := (y*dw + x)*4;
			dp[di:] = sp[si:si+4];
		}
	}
	out := display.newimage(dr, Draw->RGBA32, 0, Draw->Transparent);
	if(out == nil)
		return;
	out.writepixels(dr, dp);
	dst.draw(dr, out, nil, dr.min);
}

# a shell's content, painted in its own frame into an image of its
# own and turned onto dst: a quarter clockwise from a vertical frame
# into a horizontal one, a quarter back from a horizontal into a
# vertical
# quarter turns clockwise what is being painted will be given, by the
# orthogonal boxes it is in: an image in them is drawn turned back, to
# stand upright
turn := 0;

# A background in boxes that are turned once painted: painted as it
# will stand, on the box as it will stand, and turned back, so that
# its positions, sizes, repeats and gradients are the page's (a
# vertical box's "at right 60%" is at its right; overflow-auto-005)
bgturned(dst: ref Image, b: ref Box, r: Rect, bg: ref Style->Bg)
{
	k := turn;
	p := ref *b;
	st := ref *b.st;
	(w, h) := (r.dx(), r.dy());
	for(i := 0; i < k; i++) {
		# a quarter clockwise: the top edge goes to the right, the
		# left to the top
		(p.bt, p.br, p.bb, p.bl) = (p.bl, p.bt, p.br, p.bb);
		(p.pt, p.pr, p.pb, p.pl) = (p.pl, p.pt, p.pr, p.pb);
		(st.rtl, st.rtr, st.rbr, st.rbl) = (st.rbl, st.rtl, st.rtr, st.rbr);
		(st.bst, st.bsr, st.bsb, st.bsl) = (st.bsl, st.bst, st.bsr, st.bsb);
		(w, h) = (h, w);
	}
	p.st = st;
	(p.w, p.h) = (w, h);
	img := display.newimage(Rect((0, 0), (w, h)), Draw->RGBA32, 0, Draw->Transparent);
	if(img == nil)
		return;
	turn = 0;
	paintbg(img, p, img.r, bg);
	turn = k;
	img = rotimg(img, 4 - k);
	if(img == nil)
		return;
	dst.draw(r, img, nil, img.r.min);
}

# an image turned k quarter turns clockwise, at the origin
rotimg(img: ref Image, k: int): ref Image
{
	k = (k % 4 + 4) % 4;
	if(k == 0 || img == nil)
		return img;
	sw := img.r.dx();
	sh := img.r.dy();
	if(sw <= 0 || sh <= 0)
		return img;
	sp := array[sw*sh*4] of byte;
	src := display.newimage(Rect((0, 0), (sw, sh)), Draw->RGBA32, 0, Draw->Transparent);
	if(src == nil)
		return img;
	src.draw(src.r, img, nil, img.r.min);
	src.readpixels(src.r, sp);
	(dw, dh) := (sh, sw);
	if(k == 2)
		(dw, dh) = (sw, sh);
	dp := array[sw*sh*4] of byte;
	for(sy := 0; sy < sh; sy++)
		for(sx := 0; sx < sw; sx++) {
			dx, dy: int;
			case k {
			1 => (dx, dy) = (sh - 1 - sy, sx);
			2 => (dx, dy) = (sw - 1 - sx, sh - 1 - sy);
			* => (dx, dy) = (sy, sw - 1 - sx);
			}
			si := (sy*sw + sx)*4;
			di := (dy*dw + dx)*4;
			dp[di:] = sp[si:si+4];
		}
	out := display.newimage(Rect((0, 0), (dw, dh)), Draw->RGBA32, 0, Draw->Transparent);
	if(out == nil)
		return img;
	out.writepixels(out.r, dp);
	return out;
}

orthpaint(dst: ref Image, b: ref Box, r, clip: Rect, canvasbg: ref Box)
{
	in := b.orth;
	src := inkbounds(in, Rect((in.x, in.y), (in.x + in.w, in.y + in.h)));
	if(!rectok(src))
		return;
	img := display.newimage(src, Draw->RGBA32, 0, Draw->Transparent);
	if(img == nil)
		return;
	cw := vert(in.st.wmode);
	ot := turn;
	if(cw)
		turn = (turn + 1) % 4;
	else
		turn = (turn + 3) % 4;
	paintctx(img, in, Point(0, 0), src, canvasbg);
	turn = ot;
	W := in.w;
	H := in.h;
	o := Point(r.min.x + b.bl + b.pl, r.min.y + b.bt + b.pt);
	dr: Rect;
	if(cw)
		dr = Rect((o.x + H - src.max.y, o.y + src.min.x), (o.x + H - src.min.y, o.y + src.max.x));
	else
		dr = Rect((o.x + src.min.y, o.y + W - src.max.x), (o.x + src.max.y, o.y + W - src.min.x));
	sw := src.dx();
	sh := src.dy();
	sp := array[sw*sh*4] of byte;
	img.readpixels(src, sp);
	dw := dr.dx();
	dp := array[sw*sh*4] of byte;
	for(sy := 0; sy < sh; sy++)
		for(sx := 0; sx < sw; sx++) {
			# the destination pixel, from dr.min
			dx, dy: int;
			if(cw)
				(dx, dy) = (sh - 1 - sy, sx);
			else
				(dx, dy) = (sy, sw - 1 - sx);
			si := (sy*sw + sx)*4;
			di := (dy*dw + dx)*4;
			dp[di:] = sp[si:si+4];
		}
	out := display.newimage(dr, Draw->RGBA32, 0, Draw->Transparent);
	if(out == nil)
		return;
	out.writepixels(dr, dp);
	oclip := dst.clipr;
	dst.clipr = intersect(oclip, clip);
	dst.draw(dr, out, nil, dr.min);
	dst.clipr = oclip;
}

mmul(p, q: array of real): array of real
{
	return array[] of {
		p[0]*q[0] + p[2]*q[1], p[1]*q[0] + p[3]*q[1],
		p[0]*q[2] + p[2]*q[3], p[1]*q[2] + p[3]*q[3],
		p[0]*q[4] + p[2]*q[5] + p[4], p[1]*q[4] + p[3]*q[5] + p[5],
	};
}

max(a, b: int): int
{
	if(a > b)
		return a;
	return b;
}

# a layer's clip: the context's, and that of any overflow-clipping box
# between (a positioned box that is not a stacking context clips its
# absolutely positioned descendants all the same)
layerclip(inner: Rect, l: ref Lyr): Rect
{
	c := intersect(inner, l.clip);	# (Rect.clip leaves a rectangle it misses as it was)
	b := l.box;
	cr := b.st.cliprect;
	if(cr != nil && (b.st.position == Style->Pabsolute || b.st.position == Style->Pfixed)) {
		# clip: rect(top, right, bottom, left): offsets from the border
		# box's top and left edges, auto being that edge (CSS 2.2 §11.1.2)
		x := l.o.x + b.x;
		y := l.o.y + b.y;
		r := Rect((x, y), (x + b.w, y + b.h));
		if(cr[0].kind != Style->Lauto)
			r.min.y = y + ir(cr[0].px);
		if(cr[1].kind != Style->Lauto)
			r.max.x = x + ir(cr[1].px);
		if(cr[2].kind != Style->Lauto)
			r.max.y = y + ir(cr[2].px);
		if(cr[3].kind != Style->Lauto)
			r.min.x = x + ir(cr[3].px);
		c = intersect(c, r);
	}
	return c;
}

# the intersection of two rectangles, empty (max at min) when they miss
intersect(a, b: Rect): Rect
{
	r := Rect((max(a.min.x, b.min.x), max(a.min.y, b.min.y)), (min(a.max.x, b.max.x), min(a.max.y, b.max.y)));
	if(r.max.x < r.min.x)
		r.max.x = r.min.x;
	if(r.max.y < r.min.y)
		r.max.y = r.min.y;
	return r;
}

innerclip(b: ref Box, r, clip: Rect): Rect
{
	st := b.st;
	if(b.clip)
		return intersect(clip, r);
	# paint containment clips as overflow: clip does (Contain 2 §3.4),
	# not an inline box's
	paintc := st.contain & Style->CTpaint && b.kind != Kinline && b.kind != Ktext;
	if(st.overflowx == Style->Ovisible && st.overflowy == Style->Ovisible && !paintc)
		return clip;
	if(b.kind == Krow || isrowgroup(b) || iscolumn(b))
		return clip;	# overflow does not apply to rows, row groups and columns (CSS 2.2 §11.1.1; overflow-applies-to-001)
	if(istag(b, Dom->Thtml) || firstbody(b) && ((st.contain | b.parent.st.contain) & (Style->CTpaint | Style->CTlayout)) == 0 &&
	   b.parent.st.overflowx == Style->Ovisible && b.parent.st.overflowy == Style->Ovisible)
		return clip;	# the root's overflow, or the body's when the root's is visible, is the viewport's, not a clip of its own (Overflow 3 §3.3)
	pr := Rect((r.min.x + b.bl, r.min.y + b.bt), (r.max.x - b.br, r.max.y - b.bb));
	if(fslegs != nil && fslegof(b) != nil)
		pr.min.y = r.min.y;	# a fieldset's rendered legend, in its border, is not clipped (legend-position-relative-2)
	# (paint containment's margin only where nothing scrolls, overflow-clip-margin-008)
	# (a replaced element's hidden, scroll or auto is clip: it does not scroll, overflow-clip-margin-svg)
	rep := b.kind == Kreplaced;
	clipx := st.overflowx == Style->Oclip || paintc && st.overflowx == Style->Ovisible || rep && st.overflowx != Style->Ovisible;
	clipy := st.overflowy == Style->Oclip || paintc && st.overflowy == Style->Ovisible || rep && st.overflowy != Style->Ovisible;
	if(clipx || clipy) {
		# overflow: clip clips at overflow-clip-margin past its box
		# (Overflow 4 §3.4), and an axis left visible beside it is
		# not clipped
		vb := pr;
		case st.clipbox {
		Style->CBcontent =>
			vb = Rect((pr.min.x + b.pl, pr.min.y + b.pt), (pr.max.x - b.pr, pr.max.y - b.pb));
		Style->CBborder =>
			vb = r;
		}
		vb = vb.inset(-st.clipmargin);
		if(clipx) {
			pr.min.x = vb.min.x;
			pr.max.x = vb.max.x;
		} else if(st.overflowx == Style->Ovisible) {
			pr.min.x = clip.min.x;
			pr.max.x = clip.max.x;
		}
		if(clipy) {
			pr.min.y = vb.min.y;
			pr.max.y = vb.max.y;
		} else if(st.overflowy == Style->Ovisible) {
			pr.min.y = clip.min.y;
			pr.max.y = clip.max.y;
		}
	}
	if(!rep && (st.clipbox == Style->CBcontent || st.clipbox == Style->CBpadding && st.clipmargin < 0)) {
		# a scroller's clip edge moves in to overflow-clip-margin's,
		# never out: a content box or a negative margin clips it, a
		# border box or a positive margin is ignored
		# (overflow-clip-margin-018, -020, -021)
		vb := pr;
		if(st.clipbox == Style->CBcontent)
			vb = Rect((pr.min.x + b.pl, pr.min.y + b.pt), (pr.max.x - b.pr, pr.max.y - b.pb));
		vb = vb.inset(-st.clipmargin);
		if(!clipx && st.overflowx != Style->Ovisible) {
			pr.min.x = max(pr.min.x, vb.min.x);
			pr.max.x = min(pr.max.x, vb.max.x);
		}
		if(!clipy && st.overflowy != Style->Ovisible) {
			pr.min.y = max(pr.min.y, vb.min.y);
			pr.max.y = min(pr.max.y, vb.max.y);
		}
	}
	c := intersect(clip, pr);
	if(b.tb != nil && st.overflowy != Style->Ovisible && emptycaptions(b)) {
		# a table clips at the table box: its captions are outside
		# it (CSS 2.1 errata §11.1.1; s-11-1-1b-001), here only where
		# they paint nothing of their own
		t := tablerect(b, r);
		c = intersect(c, Rect((c.min.x, t.min.y + b.bt), (c.max.x, t.max.y - b.bb)));
	}
	return c;
}

emptycaptions(b: ref Box): int
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.st.display == Style->Dtablecaption && (k.h != 0 || len k.kids != 0))
			return 0;
	}
	return 1;
}

# a box that is a layer of its stacking context rather than flow content
islayer(k: ref Box): int
{
	return (ispositioned(k) || k.st.translated || zitem(k) || ownlayer(k.st)) && k.kind != Ktext && k.kind != Kinline;	# (opacity and its kin: painted as if positioned, at z-index 0; t32-opacity-zorder-c)
}

# a flex or grid item with a z-index: painted as if positioned, a
# stacking context of its own (Flexbox §4.3, Grid 2 §10;
# grid-z-axis-ordering-001)
zitem(k: ref Box): int
{
	return !k.st.zauto && k.parent != nil && (k.parent.kind == Kflex || k.parent.kind == Kgrid) && !k.inl && !isabs(k);
}

# a box that establishes a stacking context (CSS 2.2 §9.9.1, Position 3)
isctx(k: ref Box): int
{
	st := k.st;
	return k == painted || st.position == Style->Pfixed || ownctx(st) || st.translated ||
		ispositioned(k) && !st.zauto || zitem(k);
}

painted: ref Box;	# the root being painted
translucent: ref Box;	# the box whose opacity layer is being painted (into its own image)

# the layers of b's stacking context: positioned descendants, found
# without descending into layers or nested stacking contexts
collectlayers(b: ref Box, o: Point, clip: Rect, acc: list of ref Lyr): list of ref Lyr
{
	if(mcon(b)) {
		# in a multicol container: each layer moved into the column
		# its place in the flow falls in
		mc := mcof(b);
		rev: list of ref Lyr;
		for(mine := collectlayers0(b, o, clip, nil); mine != nil; mine = tl mine)
			rev = hd mine :: rev;
		for(mine = rev; mine != nil; mine = tl mine) {
			ly := hd mine;
			(y, y1) := lyrextent(ly, o);
			acc = mclayer(ly, mc, o, y, y1, acc);
		}
		return acc;
	}
	return collectlayers0(b, o, clip, acc);
}

# ly, in the flow of mc's box (its border box at o) from y to y1: moved
# into the column that holds it, or if it crosses columns, in each the
# part of it its piece of the flow holds (CSS Fragmentation 3;
# position-absolute-in-inline-007a)
mclayer(ly: ref Lyr, mc: ref Mc, o: Point, y, y1: int, acc: list of ref Lyr): list of ref Lyr
{
	c := 0;
	while(c + 1 < mc.n && mc.starts[c+1] >= 0 && mc.starts[c+1] <= y)
		c++;
	c1 := c;
	while(c1 + 1 < mc.n && mc.starts[c1+1] >= 0 && mc.starts[c1+1] < y1)
		c1++;
	if(c1 == c) {
		ly.o = ly.o.add(mcoff(mc, c));
		return ly :: acc;
	}
	for(; c <= c1; c++) {
		cr := noclip;
		if(c > 0)
			cr.min.y = o.y + mc.starts[0];
		if(c + 1 < mc.n)
			cr.max.y = o.y + mc.starts[0] + mc.starts[c+1] - mc.starts[c];
		acc = ref Lyr(ly.box, ly.o.add(mcoff(mc, c)), ly.z, intersect(ly.clip, cr), ly.lb, ly.rc) :: acc;
	}
	return acc;
}

absicbs: list of (ref Box, ref Box);	# absolutely positioned boxes whose containing block is a positioned inline box, and that box

# an absolutely positioned box k whose containing block is a positioned
# inline box in a multicol container, held by cb (its border box at o):
# its layer cut into that container's columns, as the inline box is
addabs(k: ref Box, o: Point, clip: Rect, acc: list of ref Lyr): list of ref Lyr
{
	g: ref Box;
	if(mcs != nil)
		for(l := absicbs; l != nil; l = tl l)
			if((hd l).t0 == k) {
				g = (hd l).t1;
				break;
			}
	if(g == nil)
		return addlayer(k, o, clip, acc);
	m := g.parent;
	while(m != nil && (m.kind == Kinline || m.kind == Kblock && m.node == 0 && !mcon(m)))
		m = m.parent;	# (and the anonymous block holding its lines beside a block it holds: position-absolute-in-inline-007b)
	if(m == nil || !mcon(m))
		return addlayer(k, o, clip, acc);
	# m's origin: up from it to k's holder
	mo := o;
	p: ref Box;
	for(p = m; p != nil && p != k.parent; p = p.parent)
		mo = mo.add(Point(p.x, p.y));
	if(p == nil) {
		# k's holder is inside m: down from m to it
		mo = o;
		for(p = k.parent; p != nil && p != m; p = p.parent)
			mo = mo.sub(Point(p.x, p.y));
		if(p == nil)
			return addlayer(k, o, clip, acc);
	}
	z := 0;
	if(!k.st.zauto)
		z = k.st.z;
	y := o.y + k.y - mo.y;
	acc = mclayer(ref Lyr(k, o, z, clip, nil, rcsfor(clip)), mcof(m), mo, y, y + k.h, acc);
	if(!isctx(k))
		acc = collectin(k, o, clip, acc);
	return acc;
}

# a layer's top and bottom in the flow of the box whose border box is at o
lyrextent(ly: ref Lyr, o: Point): (int, int)
{
	if(ly.lb == nil) {
		y := ly.o.y + ly.box.y - o.y;
		return (y, y + ly.box.h);
	}
	(y0, y1) := (0, 0);
	ok := 0;
	for(i := 0; i < len ly.lb.lines; i++) {
		ln := ly.lb.lines[i];
		for(k := 0; k < len ln.frags; k++)
			if(posof(ln.frags[k], ly.lb) == ly.box) {
				(a, b) := (ly.o.y - o.y + ln.y, ly.o.y - o.y + ln.y + ln.h);
				if(!ok || a < y0)
					y0 = a;
				if(!ok || b > y1)
					y1 = b;
				ok = 1;
				break;
			}
	}
	if(!ok)
		return (ly.o.y - o.y, ly.o.y - o.y);
	return (y0, y1);
}

collectlayers0(b: ref Box, o: Point, clip: Rect, acc: list of ref Lyr): list of ref Lyr
{
	for(pl := revboxes(b.pos); pl != nil; pl = tl pl)
		if(!isclaimed(hd pl))
			acc = addabs(hd pl, o, clip, acc);
	if(b.lines != nil) {
		if(claimed != nil)
			for(j := 0; j < len b.kids; j++)	# a fixed child this context claims, among inline content too (hypothetical-dynamic-change-001)
				if((fk := b.kids[j]).st.position == Style->Pfixed && isclaimed(fk))
					acc = addlayer(fk, rootorg, noclip, acc);
				else
					acc = claimabs(b, fk, o, noclip, acc);
		seen: list of ref Box;
		for(i := 0; i < len b.lines; i++) {
			ln := b.lines[i];
			for(k := 0; k < len ln.frags; k++) {
				f := ln.frags[k];
				if((g := posof(f, b)) != nil && !inlist(g, seen)) {
					# a relatively positioned or sticky inline box: a layer
					# in tree order, over the absolutely positioned boxes
					# before it (Appendix E; position-sticky-inline)
					seen = g :: seen;
					z := 0;
					if(!g.st.zauto)
						z = g.st.z;
					acc = ref Lyr(g, o, z, clip, b, rcsfor(clip)) :: acc;
					inlayers = g :: inlayers;
				}
				if(f.kind != Fatomic)
					continue;
				if(islayer(f.box))
					acc = addlayer(f.box, o, clip, acc);
				else if(!ownctx(f.box.st))
					acc = collectin(f.box, o, clip, acc);
			}
		}
		return floatlayers(b, o, clip, acc);
	}
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.st.position == Style->Pfixed && claimed != nil && isclaimed(k))
			acc = addlayer(k, rootorg, noclip, acc);	# this context's, where it is in the tree
		acc = claimabs(b, k, o, noclip, acc);
		if(isabs(k) || k.inl)
			continue;	# painted from its containing block's pos list
		if(islayer(k))
			acc = addlayer(k, o, clip, acc);
		else if(!ownctx(k.st))
			acc = collectin(k, o, clip, acc);
	}
	return acc;
}

# the layers in k, its border box at o in its parent's: through its
# rounded overflow clip, if it has one, as well as its clip rectangle
collectin(k: ref Box, o: Point, clip: Rect, acc: list of ref Lyr): list of ref Lyr
{
	if(!roundclip(k))
		return collectlayers(k, o.add(Point(k.x, k.y)), clipby(k, o, clip), acc);
	orcs := rcs;
	rcs = (k, kidrect(k, o)) :: rcs;
	{
		acc = collectlayers(k, o.add(Point(k.x, k.y)), clipby(k, o, clip), acc);
	} exception e {
	"*" =>
		rcs = orcs;
		raise e;
	}
	rcs = orcs;
	return acc;
}

# the rounded clips a layer clipped by clip is under: none where nothing
# clips it (a fixed box, an absolutely positioned one claimed above them)
rcsfor(clip: Rect): list of (ref Box, Rect)
{
	if(clip.eq(noclip))
		return nil;
	return rcs;
}

# clip narrowed by k's overflow, k's border box being at o
clipby(k: ref Box, o: Point, clip: Rect): Rect
{
	r := Rect((o.x + k.x, o.y + k.y), (o.x + k.x + k.w, o.y + k.y + k.h));
	return innerclip(k, r, clip);
}

# floats among inline content (in b, or in its inline boxes): not in
# the line boxes, but layers if positioned, and holding layers if not
floatlayers(b: ref Box, o: Point, clip: Rect, acc: list of ref Lyr): list of ref Lyr
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k))
			continue;
		if(k.kind == Kinline) {
			if(k.st.opacity > 0.0)
				acc = floatlayers(k, o, clip, acc);
		}
		else if(isfloat(k)) {
			if(islayer(k))
				acc = addlayer(k, o, clip, acc);
			else if(!ownctx(k.st))
				acc = collectin(k, o, clip, acc);
		}
	}
	return acc;
}

addlayer(k: ref Box, o: Point, clip: Rect, acc: list of ref Lyr): list of ref Lyr
{
	z := 0;
	if(!k.st.zauto && (ispositioned(k) || zitem(k)))	# (z-index applies to nothing else)
		z = k.st.z;
	acc = ref Lyr(k, o, z, clip, nil, rcsfor(clip)) :: acc;
	if(!isctx(k))	# its own layers belong to this context
		acc = collectin(k, o, clip, acc);
	return acc;
}

revboxes(l: list of ref Box): list of ref Box
{
	r: list of ref Box;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# in z order, tree order among equals (acc arrives reversed)
sortlayers(l: list of ref Lyr): list of ref Lyr
{
	n := len l;
	if(n == 0)
		return nil;
	a := array[n] of ref Lyr;
	for(i := n-1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	# by z-index, then document order: layers reach here by more than
	# one path (a containing block's pos list, the tree), and only the
	# document decides among equals
	for(i = 1; i < n; i++)
		for(j := i; j > 0 && before(a[j], a[j-1]); j--)
			(a[j], a[j-1]) = (a[j-1], a[j]);
	r: list of ref Lyr;
	for(i = n-1; i >= 0; i--)
		r = a[i] :: r;
	return r;
}

before(a, b: ref Lyr): int
{
	if(a.z != b.z)
		return a.z < b.z;
	return a.box.seq < b.box.seq;
}

# A box's fault in painting is the box's: it is left out and the
# rest painted (the draw device refuses a path past 2^20 pixels, and
# one such box on nodejs.org left the whole page white), and said once
# a paint
paintfault := 0;

paintself(dst: ref Image, b: ref Box, r: Rect, canvasbg: ref Box)
{
	{
		paintself0(dst, b, r, canvasbg);
	} exception e {
	"*" =>
		if(paintfault++ == 0)
			sys->fprint(sys->fildes(2), "charon: painting <%s>: %s\n", boxname(b), e);
	}
}

boxname(b: ref Box): string
{
	if(curdoc == nil || b.node <= 0 || b.node >= curdoc.n)
		return "anonymous box";
	return curdoc.nodes[b.node].name;
}

paintself0(dst: ref Image, b: ref Box, r: Rect, canvasbg: ref Box)
{
	if(textmask)
		return;	# only text goes into the mask
	if(b.tb != nil)
		r = tablerect(b, r);	# the table box: its captions lie outside its background and borders
	if(b.kind == Kcell && b.st.hideempty && !b.st.collapse && emptycell(b))
		return;	# empty-cells: hide, in the separated model: neither background nor borders (CSS 2.2 §17.6.1.1)
	if(b != canvasbg && fslegs != nil && (f := fslegof(b)) != nil) {
		paintfieldset(dst, b, r, f);
		return;
	}
	if(b == canvasbg)
		paintshadows(dst, b, r);	# the background went to the canvas; the shadow is still its own
	else if(b.kind == Krow || isrowgroup(b) || iscolumn(b))
		painttablepart(dst, b, r);
	else
		paintbackground(dst, b, r);
	if(b.tb != nil && b.tb.v != nil || b.st.collapse && b.kind == Kcell || b.kind == Krow || isrowgroup(b) || iscolumn(b))
		return;	# collapsed borders: the table paints them over its content; rows, row groups and columns have none in the separated model (§17.6.1)
	paintborders(dst, b, r);
}

# a cell with nothing in it but white space collapsed away: no element,
# no float, no text that is not a space
emptycell(b: ref Box): int
{
	for(i := 0; i < len b.kids; i++)
		if(!b.kids[i].inl && !isabs(b.kids[i]))
			return 0;
	for(i = 0; i < len b.lines; i++) {
		fr := b.lines[i].frags;
		for(j := 0; j < len fr; j++) {
			f := fr[j];
			if(f.kind != Ftext)
				return 0;
			for(c := 0; c < len f.text; c++)
				case f.text[c] {
				' ' or '\t' or '\n' or '\r' or '\f' => ;
				* => return 0;
				}
		}
	}
	return 1;
}

paintcontent(dst: ref Image, b: ref Box, r, clip: Rect, canvasbg: ref Box)
{
	if(mcs != nil && (mc := mcof(b)) != nil && mc.n > 1)
		return paintcolumnsmc(dst, b, mc, r, clip, canvasbg);
	paintcontent1(dst, b, r, clip, canvasbg);
}

paintcontent1(dst: ref Image, b: ref Box, r, clip: Rect, canvasbg: ref Box)
{
	if(b.kind == Kreplaced) {
		if(b.orth != nil)
			orthpaint(dst, b, r, clip, canvasbg);
		else if(b.st.visibility == Style->Vvisible)
			paintreplaced(dst, b, r);
		return;
	}
	if(hasitems(b)) {
		paintitems(dst, b, r.min, clip, canvasbg);
		return;
	}
	# CSS 2.2 Appendix E: the in-flow blocks' backgrounds and borders,
	# then the floats, then the inline content, each in tree order
	flowbgs(dst, b, r.min, clip, canvasbg);
	flowfloats(dst, b, r.min, clip, canvasbg);
	flowinline(dst, b, r.min, clip, canvasbg);
}

# a flex or grid container: its items paint as inline blocks do, each
# whole before the next, in order-modified document order (Flexbox
# §5.4, Grid 2 §10), in the inline content pass of the flow it is in
# (column-fill-reverse-definite-size-001)
# an in-flow block whose overflow clip has rounded corners: what it
# holds is painted whole in the inline content pass, through the curve
roundclip(k: ref Box): int
{
	st := k.st;
	return st.overflowx != Style->Ovisible && st.overflowy != Style->Ovisible && !textmask && hasradius(k) &&
		!istag(k, Dom->Thtml) && !(firstbody(k) && k.parent.st.overflowx == Style->Ovisible && k.parent.st.overflowy == Style->Ovisible);
}

hasitems(b: ref Box): int
{
	return (b.kind == Kflex || b.kind == Kgrid) && b.lines == nil;
}

paintitems(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k) || islayer(k))
			continue;	# (a float is an item like any other: float does not apply)
		paintflow(dst, k, o, clip, canvasbg);
	}
}

# the in-flow block-level boxes of the flow b holds, not stacking
# contexts of their own
inflowblock(k: ref Box): int
{
	return !k.inl && !isabs(k) && !islayer(k) && !isfloat(k) && !ownctx(k.st);	# (a stacking context paints itself whole)
}

kidrect(k: ref Box, o: Point): Rect
{
	return Rect((o.x + k.x, o.y + k.y), (o.x + k.x + k.w, o.y + k.y + k.h));
}

offscreen(k: ref Box, r, clip: Rect): int
{
	return r.min.y > clip.max.y || r.max.y < clip.min.y && k.kind != Kinline && !overflows(k);
}

withclip(dst: ref Image, clip: Rect): Rect
{
	oclip := dst.clipr;
	dst.clipr = clip;
	return oclip;
}

flowbgs(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	if(b.lines != nil)
		return;
	if(b.tb != nil && b.tb.v != nil)
		paintcolumns(dst, b, o);	# (separated, each cell has them under it: table-backgrounds-bs-column-001)
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(!inflowblock(k))
			continue;
		r := kidrect(k, o);
		if(offscreen(k, r, clip))
			continue;
		if(k.st.visibility == Style->Vvisible)
			paintself(dst, k, r, canvasbg);
		if(k.kind == Kreplaced || hasitems(k) || mcon(k) || roundclip(k))
			continue;	# (a multicol container's content painted whole in the inline pass, column by column; a rounded clip's through it, there)
		inner := innerclip(k, r, clip);
		if(rectok(inner)) {
			oc := withclip(dst, inner);
			flowbgs(dst, k, r.min, inner, canvasbg);
			dst.clipr = oc;
		}
	}
	if(b.tb != nil && b.tb.v != nil && b.st.visibility == Style->Vvisible)
		paintcollapsed(dst, b, Rect(o, (o.x + b.w, o.y + b.h)));	# over the cells' backgrounds, under their content
}

# A table's columns' and column groups' backgrounds, over its own and
# under the rows' (CSS 2.2 §17.5.1), each on the box placecolumns gave it.
paintcolumns(dst: ref Image, b: ref Box, o: Point)
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(!iscolumn(k))
			continue;
		if(k.st.visibility == Style->Vvisible && k.w > 0 && !k.st.collapse)
			paintbackground(dst, k, kidrect(k, o));	# (collapsed, the cells' share of it is painted with the table's kids: collapsed-border-large-cell)
		for(j := 0; j < len k.kids; j++) {
			col := k.kids[j];
			if(iscolumn(col) && col.st.visibility == Style->Vvisible && col.w > 0)
				paintbackground(dst, col, kidrect(col, Point(o.x + k.x, o.y + k.y)));	# a column's box is in its group's
		}
	}
}

# floats, each painted whole, as if a stacking context
flowfloats(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(isabs(k) || islayer(k))
			continue;
		if(isfloat(k)) {
			paintflow(dst, k, o, clip, canvasbg);
			continue;
		}
		if(k.kind == Kinline) {
			# a float inside an inline box; an invisible box hides it
			# (translucent ones are not composited yet)
			if(k.st.opacity > 0.0)
				flowfloats(dst, k, o, clip, canvasbg);
			continue;
		}
		if(!inflowblock(k) || k.kind == Kreplaced || hasitems(k) || mcon(k) || roundclip(k))
			continue;
		r := kidrect(k, o);
		inner := innerclip(k, r, clip);
		if(rectok(inner)) {
			oc := withclip(dst, inner);
			flowfloats(dst, k, r.min, inner, canvasbg);
			dst.clipr = oc;
		}
	}
}

flowinline(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	if(b.pfx == 0.0 || b == pfxbox)
		return flowinline1(dst, b, o, clip, canvasbg);
	(opfx, obox) := (paintfx, pfxbox);
	paintfx += b.pfx;	# its text where it would be, to the fraction (a cell's)
	pfxbox = b;
	flowinline1(dst, b, o, clip, canvasbg);
	(paintfx, pfxbox) = (opfx, obox);
}

flowinline1(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	if(b.lines != nil) {
		paintlines(dst, b, o, clip, canvasbg);
		return;
	}
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(islayer(k) && !k.inl && !isabs(k) && !isfloat(k))
			layermarkers(dst, k, k, o.add(Point(k.x, k.y)));
		if(k.inl || isabs(k) || islayer(k) || isfloat(k))
			continue;
		if(ownctx(k.st)) {
			paintctx(dst, k, o, clip, canvasbg);	# a stacking context of its own
			continue;
		}
		r := kidrect(k, o);
		if(offscreen(k, r, clip))
			continue;
		if(k.kind == Kreplaced) {
			if(k.st.visibility == Style->Vvisible)
				paintreplaced(dst, k, r);
		} else if(roundclip(k) && !hasitems(k) && !mcon(k)) {
			# its content, backgrounds and floats too, through its
			# rounded clip (overflow-clip-margin-border-radius)
			inner := innerclip(k, r, clip);
			if(rectok(inner))
				clippedcontent(dst, k, r, inner, clip, canvasbg);
		} else {
			inner := innerclip(k, r, clip);
			if(rectok(inner)) {
				oc := withclip(dst, inner);
				if(hasitems(k))
					paintitems(dst, k, r.min, inner, canvasbg);
				else if(mcon(k))
					paintcolumnsmc(dst, k, mcof(k), r, inner, canvasbg);
				else
					flowinline(dst, k, r.min, inner, canvasbg);
				dst.clipr = oc;
			}
		}
		flowoutline(dst, k, r, clip);
	}
}

# An outside marker its item has put on the first line of a positioned
# block in it is the item's, painted with the item's inline content,
# under the block (outside-marker-covered-by-relpos-block-link): the
# outermost layer between the line's box b and the item, or nil
markerlayer(b: ref Box, f: ref Frag): ref Box
{
	l: ref Box;
	for(p := b; p != nil; p = p.parent) {
		if(p.node == f.box.node && p.kind != Kinline && p.kind != Kmarker)
			return l;
		if(islayer(p))
			l = p;
	}
	return nil;
}

# the markers on the first line of the layer k (at o) that are its
# items' outside it, in the flow k is skipped from
layermarkers(dst: ref Image, k, t: ref Box, o: Point)
{
	while(t.lines == nil) {
		nt: ref Box;
		for(i := 0; i < len t.kids; i++)
			if(!isoof(t.kids[i]) && isblocklevel(t.kids[i])) {
				nt = t.kids[i];
				break;
			}
		if(nt == nil)
			return;
		t = nt;
		o = o.add(Point(t.x, t.y));
	}
	if(len t.lines == 0)
		return;
	ln := t.lines[0];
	for(i := 0; i < len ln.frags; i++) {
		f := ln.frags[i];
		if(f.kind == Ftext && f.box != nil && f.box.kind == Kmarker && f.box.st.visibility == Style->Vvisible && markerlayer(t, f) == k) {
			(ofl, obase) := (linefl, lineflbase);
			(linefl, lineflbase) = (ln.fl, t.st.color);
			painttext(dst, f, o);
			(linefl, lineflbase) = (ofl, obase);
		}
	}
}

# a box in normal flow (not a layer): itself and its content
# A float in a line-clamp container's formatting context is clipped
# at the container's block-end content edge, and nowhere else (Overflow
# 4 §4.1; line-clamp-with-floats-006, -008, -011, -017).  o is the
# origin k's position is taken from: its parent's border box, or its
# containing block's when the parent is inline.
clampclip(k: ref Box, o: Point, clip: Rect): Rect
{
	if(!isfloat(k))
		return clip;
	for(p := k.parent; p != nil; p = p.parent) {
		if(clampof(p) != 0) {
			if((y := o.y + p.h - p.bb - p.pb) < clip.max.y)
				clip.max.y = max(clip.min.y, y);
			return clip;
		}
		if(p.kind == Kinline)
			continue;
		if(isbfc(p))
			break;
		o = o.sub(Point(p.x, p.y));
	}
	return clip;
}

paintflow(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	if(b.pfx == 0.0 || b == pfxbox)
		return paintflow1(dst, b, o, clip, canvasbg);
	(opfx, obox) := (paintfx, pfxbox);
	paintfx += b.pfx;	# as flowinline: whichever way its content is reached
	pfxbox = b;
	paintflow1(dst, b, o, clip, canvasbg);
	(paintfx, pfxbox) = (opfx, obox);
}

paintflow1(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	st := b.st;
	if(ownctx(st)) {
		paintctx(dst, b, o, clip, canvasbg);	# a stacking context of its own
		return;
	}
	if((cc := clampclip(b, o, clip)).max.y != clip.max.y) {
		oc := withclip(dst, intersect(dst.clipr, cc));
		paintflow2(dst, b, o, cc, canvasbg);
		dst.clipr = oc;
	} else
		paintflow2(dst, b, o, clip, canvasbg);
}

paintflow2(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	st := b.st;
	r := Rect((o.x + b.x, o.y + b.y), (o.x + b.x + b.w, o.y + b.y + b.h));
	if(r.min.y > clip.max.y || r.max.y < clip.min.y && b.kind != Kinline && !overflows(b))
		return;
	if(st.visibility == Style->Vvisible)
		paintself(dst, b, r, canvasbg);
	inner := innerclip(b, r, clip);
	clippedcontent(dst, b, r, inner, clip, canvasbg);
	flowoutline(dst, b, r, clip);
}

outq: list of (ref Image, ref Box, Rect, Rect);	# the outlines a stacking context paints last
outdefer := 0;

flowoutline(dst: ref Image, b: ref Box, r, clip: Rect)
{
	st := b.st;
	if(textmask || st.visibility != Style->Vvisible || st.outlinew <= 0 || st.outlines == Style->Bnone)
		return;
	if(outdefer)
		outq = (dst, b, r, clip) :: outq;
	else
		paintoutline(dst, b, r, clip);
}

# could b's content paint outside its box?
overflows(b: ref Box): int
{
	return b.st.overflowy == Style->Ovisible;
}

paintoutline(dst: ref Image, b: ref Box, r, clip: Rect)
{
	st := b.st;
	if(textmask || st.visibility != Style->Vvisible || st.outlinew <= 0 || st.outlines == Style->Bnone)
		return;
	if(iscolumn(b))
		return;	# columns and column groups are not rendered boxes (outline-applies-to-005)
	oclip := dst.clipr;
	dst.clipr = clip;
	w := st.outlinew;
	orect := r.inset(-(st.outlineoff + w));
	edge(dst, orect, w, st.outlinec, st.outlines);
	dst.clipr = oclip;
}

rectok(r: Rect): int
{
	return r.dx() > 0 && r.dy() > 0;
}

# Paint b into a layer and composite it with its opacity.
layer(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	r := Rect((o.x + b.x, o.y + b.y), (o.x + b.x + b.w, o.y + b.y + b.h));
	# what it paints is where its translation takes it (paintctx moves
	# it inside the layer): Astro's hero glow, a blurred image moved
	# left by half its width, was cut off at its untranslated box
	if(b.st.translated && b.st.tfs == nil)
		r = r.addpt(Point(res(b.st.tx, b.w), res(b.st.ty, b.h)));
	else if(b.st.translated && b.st.tfs != nil && clip.dx() <= 8192 && clip.dy() <= 8192)
		r = clip;	# warped inside the layer, to anywhere: all that can show
	# a blur takes in, and spreads out to, three deviations around
	spread := 0;
	for(i := 0; i < len b.st.filter; i++)
		if(b.st.filter[i].op == Style->Fblur)
			spread += int math->ceil(3.0 * b.st.filter[i].v);
	(lr, ok) := clip.clip(layerbounds(b, r).inset(-spread));
	if(!ok || !rectok(lr))
		return;
	pr := lr;	# what is painted: what shows, and what blurs into it
	if(spread > 0)
		(pr, nil) = clip.inset(-spread).clip(layerbounds(b, r).inset(-spread));
	img := display.newimage(pr, Draw->RGBA32, 0, Draw->Transparent);
	if(img == nil)
		return;
	outer := translucent;
	translucent = b;
	paintctx(img, b, o, pr, canvasbg);
	translucent = outer;
	if(b.st.filter != nil)
		if(!noeffects)
			filter(img, b.st.filter);
	if(b.st.clippoly != nil) {
		# clip-path: polygon(), its points against the border box
		# where it is drawn
		br := Rect((o.x + b.x, o.y + b.y), (o.x + b.x + b.w, o.y + b.y + b.h));
		if(b.st.translated && b.st.tfs == nil)
			br = br.addpt(Point(res(b.st.tx, b.w), res(b.st.ty, b.h)));
		pts := b.st.clippoly;
		path := Path.new();
		for(k := 0; k + 1 < len pts; k += 2) {
			x := real br.min.x + pts[k].resolve(real b.w);
			y := real br.min.y + pts[k+1].resolve(real b.h);
			if(k == 0)
				path.moveto(x, y);
			else
				path.lineto(x, y);
		}
		path.close();
		pm := display.newimage(pr, Draw->GREY8, 0, Draw->Black);
		cut := display.newimage(pr, Draw->RGBA32, 0, Draw->Transparent);
		if(pm == nil || cut == nil)
			return;
		pm.fillpath(path, b.st.clipwind, display.white, (0, 0));
		cut.draw(pr, img, pm, pr.min);
		img = cut;
	}
	a := int (b.st.opacity * 255.0);
	if(textmask)
		a = 255;	# its glyphs in background-clip: text's mask, not dimmed (clip-text-stacking-context-child)
	mask := display.newimage(Rect((0, 0), (1, 1)), Draw->GREY8, 1, (a << 24) | (a << 16) | (a << 8) | 255);
	if(hasmask(b.st)) {
		# the mask layers' alpha, laid out over the border box as
		# background layers are; an image that is not there masks
		# all of it (Masking 1 §6.1), so a failed icon shows nothing
		m := display.newimage(lr, Draw->RGBA32, 0, Draw->Transparent);
		if(m == nil)
			return;
		for(i := len b.st.mask - 1; i >= 0; i--)
			if(b.st.mask[i].img != nil)
				paintbg(m, b, r, b.st.mask[i]);
		if(a < 255) {
			mo := display.newimage(lr, Draw->RGBA32, 0, Draw->Transparent);
			if(mo == nil)
				return;
			mo.draw(lr, m, mask, lr.min);
			m = mo;
		}
		mask = m;
	}
	dst.draw(lr, img, mask, lr.min);
}

# painted into a layer of its own: translucent, masked or filtered
ownlayer(st: ref St): int
{
	return st.opacity < 1.0 || hasmask(st) || st.filter != nil || st.clippoly != nil;
}

# a stacking context though not positioned: a layer of its own, or
# isolated, blended, clipped to a path, or contained (Position 3 §3.4,
# Compositing 1 §3.2, Masking 1 §3, Containment 2 §3)
ownctx(st: ref St): int
{
	return ownlayer(st) || st.ctx != 0 || st.contain & (Style->CTpaint|Style->CTlayout);
}

# Apply a filter's functions, in order, to img's pixels (Filter
# Effects 1 §13).  They are premultiplied: a colour function works on
# the colour without its alpha.
filter(img: ref Image, fl: array of Style->Filt)
{
	r := img.r;
	w := r.dx();
	h := r.dy();
	buf := array[w*h*4] of byte;
	if(img.readpixels(r, buf) != len buf)
		return;
	for(i := 0; i < len fl; i++) {
		f := fl[i];
		case f.op {
		Style->Fblur =>
			if(f.v > 0.0)
				blur(buf, w, h, f.v);
		Style->Fopacity =>
			a := int (f.v * 256.0);
			for(k := 0; k < len buf; k++)
				buf[k] = byte ((int buf[k] * a) >> 8);
		* =>
			m := colourmatrix(f);
			for(k := 0; k < len buf; k += 4) {
				a := int buf[k];
				if(a == 0)
					continue;
				# bytes: alpha, blue, green, red
				ra := real a;
				cr := real buf[k+3] / ra;
				cg := real buf[k+2] / ra;
				cb := real buf[k+1] / ra;
				buf[k+3] = unit8(m[0]*cr + m[1]*cg + m[2]*cb + m[3], ra);
				buf[k+2] = unit8(m[4]*cr + m[5]*cg + m[6]*cb + m[7], ra);
				buf[k+1] = unit8(m[8]*cr + m[9]*cg + m[10]*cb + m[11], ra);
			}
		}
	}
	img.writepixels(r, buf);
}

# v, a colour from 0 to 1, clamped and premultiplied by alpha a
unit8(v, a: real): byte
{
	if(v < 0.0)
		v = 0.0;
	if(v > 1.0)
		v = 1.0;
	return byte int (v * a);
}

# a colour function's 3x4 matrix, rows red, green, blue: three
# weights and an offset (Filter Effects 1 §13.1, the feColorMatrix
# and feComponentTransfer each is)
colourmatrix(f: Style->Filt): array of real
{
	v := f.v;
	case f.op {
	Style->Fbrightness =>
		return array[] of {v, 0.0, 0.0, 0.0, 0.0, v, 0.0, 0.0, 0.0, 0.0, v, 0.0};
	Style->Fcontrast =>
		c := 0.5 - 0.5*v;
		return array[] of {v, 0.0, 0.0, c, 0.0, v, 0.0, c, 0.0, 0.0, v, c};
	Style->Finvert =>
		s := 1.0 - 2.0*v;
		return array[] of {s, 0.0, 0.0, v, 0.0, s, 0.0, v, 0.0, 0.0, s, v};
	Style->Fgrayscale =>
		g := 1.0 - v;
		return array[] of {
			0.2126 + 0.7874*g, 0.7152 - 0.7152*g, 0.0722 - 0.0722*g, 0.0,
			0.2126 - 0.2126*g, 0.7152 + 0.2848*g, 0.0722 - 0.0722*g, 0.0,
			0.2126 - 0.2126*g, 0.7152 - 0.7152*g, 0.0722 + 0.9278*g, 0.0};
	Style->Fsepia =>
		g := 1.0 - v;
		return array[] of {
			0.393 + 0.607*g, 0.769 - 0.769*g, 0.189 - 0.189*g, 0.0,
			0.349 - 0.349*g, 0.686 + 0.314*g, 0.168 - 0.168*g, 0.0,
			0.272 - 0.272*g, 0.534 - 0.534*g, 0.131 + 0.869*g, 0.0};
	Style->Fsaturate =>
		return array[] of {
			0.213 + 0.787*v, 0.715 - 0.715*v, 0.072 - 0.072*v, 0.0,
			0.213 - 0.213*v, 0.715 + 0.285*v, 0.072 - 0.072*v, 0.0,
			0.213 - 0.213*v, 0.715 - 0.715*v, 0.072 + 0.928*v, 0.0};
	Style->Fhuerotate =>
		c := math->cos(v);
		s := math->sin(v);
		return array[] of {
			0.213 + c*0.787 - s*0.213, 0.715 - c*0.715 - s*0.715, 0.072 - c*0.072 + s*0.928, 0.0,
			0.213 - c*0.213 + s*0.143, 0.715 + c*0.285 + s*0.140, 0.072 - c*0.072 - s*0.283, 0.0,
			0.213 - c*0.213 - s*0.787, 0.715 - c*0.715 + s*0.715, 0.072 + c*0.928 + s*0.072, 0.0};
	}
	return array[] of {1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0};
}

# A Gaussian blur of standard deviation sigma over w×h premultiplied
# pixels, transparent beyond them, as three box blurs (which is how
# browsers draw it: Filter Effects 1 §15.24).  A wide one is blurred
# at a fraction of the size and scaled back up.
blur(buf: array of byte, w, h: int, sigma: real)
{
	d := 1;
	if(sigma > 6.0)
		d = int (sigma / 3.0);
	sw := (w + d - 1) / d;
	sh := (h + d - 1) / d;
	n := sw * sh;
	# the channels, each a plane of sw×sh
	ch := array[4*n] of {* => 0};
	if(d == 1) {
		for(j := 0; j < n; j++) {
			k := 4*j;
			ch[j] = int buf[k];
			ch[n+j] = int buf[k+1];
			ch[2*n+j] = int buf[k+2];
			ch[3*n+j] = int buf[k+3];
		}
	} else {
		# down: each d×d block's mean, from a 2×2 sample of it (a
		# blur this wide loses any detail finer than that)
		q := d / 4;
		for(by := 0; by < sh; by++)
			for(bx := 0; bx < sw; bx++) {
				(a0, a1, a2, a3) := (0, 0, 0, 0);
				for(sy := 0; sy < 2; sy++) {
					y := by*d + q + sy*(d/2);
					if(y >= h)
						continue;
					for(sx := 0; sx < 2; sx++) {
						x := bx*d + q + sx*(d/2);
						if(x >= w)
							continue;
						k := (y*w + x) * 4;
						a0 += int buf[k];
						a1 += int buf[k+1];
						a2 += int buf[k+2];
						a3 += int buf[k+3];
					}
				}
				j := by*sw + bx;
				(ch[j], ch[n+j], ch[2*n+j], ch[3*n+j]) = (a0/4, a1/4, a2/4, a3/4);
			}
	}
	s := sigma / real d;
	sizes := boxsizes(s);
	tmp := array[n] of int;
	for(c := 0; c < 4; c++) {
		plane := ch[c*n:(c+1)*n];
		for(p := 0; p < 3; p++) {
			boxpass(plane, tmp, sw, sh, sizes[p] / 2, 1);
			boxpass(tmp, plane, sw, sh, sizes[p] / 2, 0);
		}
	}
	if(d == 1) {
		for(j := 0; j < n; j++) {
			a := clamp8(ch[j]);
			k := 4*j;
			buf[k] = byte a;
			for(c = 1; c < 4; c++) {
				v := clamp8(ch[c*n+j]);
				if(v > a)
					v = a;	# a colour never exceeds its alpha, premultiplied
				buf[k+c] = byte v;
			}
		}
		return;
	}
	# up: bilinear between block centres, weights in 256ths: each row
	# of blocks first, then along it
	xs0 := array[w] of int;
	xs1 := array[w] of int;
	xw := array[w] of int;
	for(x := 0; x < w; x++)
		(xs0[x], xs1[x], xw[x]) = upsample(x, d, sw);
	row := array[4*sw] of int;
	for(y := 0; y < h; y++) {
		(y0, y1, wy) := upsample(y, d, sh);
		for(c = 0; c < 4; c++) {
			o0 := c*n + y0*sw;
			o1 := c*n + y1*sw;
			for(bx := 0; bx < sw; bx++)
				row[c*sw+bx] = ch[o0+bx]*(256-wy) + ch[o1+bx]*wy;
		}
		k := y*w*4;
		for(x = 0; x < w; x++) {
			(x0, x1, wx) := (xs0[x], xs1[x], xw[x]);
			a := clamp8((row[x0]*(256-wx) + row[x1]*wx) >> 16);
			buf[k] = byte a;
			if(a == 0) {
				buf[k+1] = buf[k+2] = buf[k+3] = byte 0;
			} else
				for(c = 1; c < 4; c++) {
					o := c*sw;
					v := clamp8((row[o+x0]*(256-wx) + row[o+x1]*wx) >> 16);
					if(v > a)
						v = a;
					buf[k+c] = byte v;
				}
			k += 4;
		}
	}
}

# pixel i of a d-times scaling of m samples: the two samples either
# side of it and the second's weight, in 256ths
upsample(i, d, m: int): (int, int, int)
{
	f := (real i + 0.5) / real d - 0.5;
	i0 := int math->floor(f);
	wt := int ((f - real i0) * 256.0);
	i1 := i0 + 1;
	if(i0 < 0)
		i0 = 0;
	if(i0 >= m)
		i0 = m - 1;
	if(i1 >= m)
		i1 = m - 1;
	return (i0, i1, wt);
}

clamp8(v: int): int
{
	if(v < 0)
		return 0;
	if(v > 255)
		return 255;
	return v;
}

# three box widths whose passes make a Gaussian of deviation s (odd,
# the narrower ones first)
boxsizes(s: real): array of int
{
	wl := int math->floor(math->sqrt(12.0*s*s/3.0 + 1.0));
	if(wl % 2 == 0)
		wl--;
	if(wl < 1)
		wl = 1;
	wu := wl + 2;
	m := int ((12.0*s*s - 3.0*real (wl*wl) - 12.0*real wl - 9.0) / real (-4*wl - 4));
	sz := array[3] of int;
	for(i := 0; i < 3; i++)
		if(i < m)
			sz[i] = wl;
		else
			sz[i] = wu;
	return sz;
}

# one box blur of radius r along rows (horiz) or columns, from src to dst
boxpass(src, dst: array of int, w, h, r: int, horiz: int)
{
	if(r <= 0) {
		dst[0:] = src;
		return;
	}
	span := 2*r + 1;
	(lines, along, step, stride) := (h, w, 1, w);
	if(!horiz)
		(lines, along, step, stride) = (w, h, w, 1);
	for(l := 0; l < lines; l++) {
		base := l * stride;
		sum := 0;
		for(i := 0; i < r && i < along; i++)
			sum += src[base + i*step];
		for(i = 0; i < along; i++) {
			if(i + r < along)
				sum += src[base + (i+r)*step];
			if(i - r - 1 >= 0)
				sum -= src[base + (i-r-1)*step];
			dst[base + i*step] = sum / span;
		}
	}
}

hasmask(st: ref St): int
{
	for(i := 0; i < len st.mask; i++)
		if(st.mask[i].img != nil)
			return 1;
	return 0;
}

# what clips a layer of a context: the context's overflow, but for a
# box whose containing block is outside it (claimabs)
ctxinner(inner, clip: Rect, l: ref Lyr): Rect
{
	if(claimedabs != nil && claimcb(l.box) != nil)
		return clip;
	return inner;
}

# a generous bound on what b paints: its box, its descendants' boxes
inkbounds(b: ref Box, r: Rect): Rect
{
	return r.inset(-64);
}

# what an opacity layer of b must hold: inkbounds, and what overflows
# b further than that
layerbounds(b: ref Box, r: Rect): Rect
{
	e := r.inset(-64);
	for(cl := claimedabs; cl != nil; cl = tl cl)	# (one it claims is anywhere its containing block puts it)
		if((hd cl).t2 == b)
			return r.inset(-NOCLIP/2);
	if(isscroller(b) || b.st.overflowx == Style->Oclip && b.st.overflowy == Style->Oclip)
		return e;
	# what overflows it, further than that (a box of no height whose
	# content shows: position-absolute-under-non-containing-stacking-context-ref)
	(mx, my) := descmax(b, r.min.x, r.min.y, e.max.x, e.max.y);
	(nx, ny) := descmin(b, r.min.x, r.min.y, e.min.x, e.min.y);
	return Rect((nx, ny), (mx, my));
}

paintshadows(dst: ref Image, b: ref Box, r: Rect)
{
	if(noeffects)
		return;
	st := b.st;
	for(i := len st.shadows - 1; i >= 0; i--) {
		s := shcol(st.shadows[i], st);
		if(s.inset || !visible(s.color))
			continue;
		sr := Rect((r.min.x + int s.x - int s.spread, r.min.y + int s.y - int s.spread),
			(r.max.x + int s.x + int s.spread, r.max.y + int s.y + int s.spread));
		blur := int s.blur;
		if(blur <= 0)
			shadowfill(dst, b, sr, r, s.color);
		else {
			# approximate the blur with a few widening translucent
			# layers, each band's coverage a Gaussian's of sigma blur/2
			# (Backgrounds 3 §7.1.1) and the inside as solid as the
			# colour: z-index -1 content under it does not show
			# through (overflow-clip-margin-003)
			c := s.color;
			ca := real (c & 255) / 255.0;
			cov := array[] of {0.04, 0.11, 0.23, 0.6, 1.0};	# what has been laid down by each band, out to in
			was := 0.0;
			for(k := 4; k >= 0; k--) {
				want := cov[4-k] * ca;
				la := 1.0;
				if(was < 1.0)
					la = 1.0 - (1.0 - want) / (1.0 - was);
				was = want;
				a := int (la * 255.0 + 0.5);
				if(a <= 0)
					continue;
				if(a > 255)
					a = 255;
				rr := sr.inset(-blur*k/4);
				if(k == 0)
					rr = sr.inset(blur/2);
				shadowfill(dst, b, rr, r, (c & int 16rFFFFFF00) | a);
			}
		}
	}
}

# The background of a row, row group, column or column group shows
# only through its cells: the spacing between them is the table's
# (CSS 2.2 §17.5.1).  It is positioned on the part's own box and
# painted once per cell, clipped to the cell.
painttablepart(dst: ref Image, b: ref Box, r: Rect)
{
	st := b.st;
	paintshadows(dst, b, r);	# a shadow is the part's own box's (box-shadow-table-row-display)
	if(!visible(st.bgcolor) && len st.bg == 0)
		return;
	oclip := dst.clipr;
	cells := partcells(b, r);
	# a row's or row group's box, as its background is placed on, runs
	# from its first cell's edge to its last's: the spacing outside
	# them is the table's (Chromium; background-position-applies-to-001a)
	pr := r;
	if((b.kind == Krow || isrowgroup(b)) && cells != nil) {
		(x0, x1) := ((hd cells).min.x, (hd cells).max.x);
		for(l := tl cells; l != nil; l = tl l) {
			if((hd l).min.x < x0)
				x0 = (hd l).min.x;
			if((hd l).max.x > x1)
				x1 = (hd l).max.x;
		}
		pr = Rect((x0, r.min.y), (x1, r.max.y));
	}
	# the colour fills each cell it shows through, the whole cell,
	# one that spans out of the part too; the images are placed on the
	# part's box (Chromium; background-image-column, -row)
	st0 := b.st;
	ist := st0;
	if(visible(st0.bgcolor)) {
		ist = ref *st0;
		ist.bgcolor = 0;
	}
	for(cl := cells; cl != nil; cl = tl cl) {
		dst.clipr = intersect(oclip, hd cl);
		if(!rectok(dst.clipr))
			continue;
		if(visible(st0.bgcolor))
			dst.draw(hd cl, colorimg(st0.bgcolor), nil, (0, 0));
		if(len st0.bg > 0) {
			b.st = ist;
			paintbackground(dst, b, pr);
			b.st = st0;
		}
	}
	dst.clipr = oclip;
}

# the cells a table part's background shows through, as rectangles
# on the canvas: a row's or row group's own, a column's those its
# columns cross
partcells(b: ref Box, r: Rect): list of Rect
{
	cl: list of Rect;
	if(b.kind == Krow)
		return rowcells(b, r.min, nil);
	if(isrowgroup(b)) {
		for(i := 0; i < len b.kids; i++)
			if(b.kids[i].kind == Krow)
				cl = rowcells(b.kids[i], Point(r.min.x + b.kids[i].x, r.min.y + b.kids[i].y), cl);
		return cl;
	}
	# a column: the table's origin from its own, through a group's
	o := Point(r.min.x - b.x, r.min.y - b.y);
	t := b.parent;
	if(t != nil && t.kind != Ktable) {
		o = Point(o.x - t.x, o.y - t.y);
		t = t.parent;
	}
	if(t == nil || t.kind != Ktable)
		return nil;
	all: list of Rect;
	for(i := 0; i < len t.kids; i++) {
		k := t.kids[i];
		if(k.kind == Krow)
			all = rowcells(k, Point(o.x + k.x, o.y + k.y), all);
		else if(isrowgroup(k))
			for(j := 0; j < len k.kids; j++)
				if(k.kids[j].kind == Krow)
					all = rowcells(k.kids[j], Point(o.x + k.x + k.kids[j].x, o.y + k.y + k.kids[j].y), all);
	}
	for(; all != nil; all = tl all) {
		c := hd all;
		if(c.min.x < r.max.x && c.max.x > r.min.x)
			cl = c :: cl;
	}
	return cl;
}

rowcells(row: ref Box, o: Point, cl: list of Rect): list of Rect
{
	for(i := 0; i < len row.kids; i++) {
		k := row.kids[i];
		if(k.kind == Kcell && !isoof(k))
			cl = kidrect(k, o) :: cl;
	}
	return cl;
}

paintbackground(dst: ref Image, b: ref Box, r: Rect)
{
	paintshadows(dst, b, r);
	ck := bgclip(b.st);
	if(mixedclips(b.st))
		mixedbackground(dst, b, r);
	else if(ck == Style->BOXtext || ck == Style->BOXborderarea)
		maskedbackground(dst, b, r, ck);
	else
		plainbackground(dst, b, r);
	paintinsetshadows(dst, b, r);
}

masked(ck: int): int
{
	return ck == Style->BOXtext || ck == Style->BOXborderarea;
}

# layers clipped to text or the border area beside others clipped to a box
mixedclips(st: ref St): int
{
	if(st.bg == nil || len st.bg < 2)
		return 0;
	m := masked(st.bg[len st.bg - 1].clip);
	for(i := 0; i < len st.bg - 1; i++)
		if(st.bg[i].img != nil && masked(st.bg[i].clip) != m)
			return 1;
	return 0;
}

# each layer through its own clip, the colour's the last layer's
# (clip-border-area-multiple-backgrounds)
mixedbackground(dst: ref Image, b: ref Box, r: Rect)
{
	st := b.st;
	ck := bgclip(st);
	if(visible(bcolor(st, st.bgcolor))) {
		if(masked(ck)) {
			layer := maskedlayer(dst, r);
			if(layer != nil) {
				fillbox(layer, b, r, bcolor(st, st.bgcolor));
				throughmask(dst, layer, b, r, ck);
			}
		} else {
			br := bgcliprect(b, r, ck, bglocal(st));
			fillboxin(dst, b, br, r, bcolor(st, st.bgcolor));
		}
	}
	for(i := len st.bg - 1; i >= 0; i--) {
		if(st.bg[i].img == nil)
			continue;
		if(masked(st.bg[i].clip)) {
			layer := maskedlayer(dst, r);
			if(layer != nil) {
				paintbg(layer, b, r, st.bg[i]);
				throughmask(dst, layer, b, r, st.bg[i].clip);
			}
		} else
			paintbg(dst, b, r, st.bg[i]);
	}
}

maskedlayer(dst: ref Image, r: Rect): ref Image
{
	(lr, ok) := dst.clipr.clip(r);
	if(!ok || !rectok(lr))
		return nil;
	return display.newimage(lr, Draw->RGBA32, 0, Draw->Transparent);
}

throughmask(dst, layer: ref Image, b: ref Box, r: Rect, ck: int)
{
	lr := layer.r;
	m := display.newimage(lr, Draw->GREY8, 0, Draw->Black);
	if(m == nil)
		return;
	if(ck == Style->BOXborderarea)
		borderareamask(m, b, r, 1, 1);
	else {
		textglyphs(m, b, r, lr);
	}
	dst.draw(lr, layer, m, lr.min);
}

# Inset shadows, over the background and under the border (Backgrounds
# 3 §7.1.1): the padding box, less itself moved by the offset and
# shrunk by the spread, clipped to the padding box
# a shadow with its currentcolor the box's colour
shcol(s: ref Style->Shadow, st: ref Style->St): ref Style->Shadow
{
	if(s.color != Style->Ccurrent)
		return s;
	return ref Style->Shadow(s.x, s.y, s.blur, s.spread, st.color, s.inset);
}

paintinsetshadows(dst: ref Image, b: ref Box, r: Rect)
{
	if(noeffects)
		return;
	st := b.st;
	pr := Rect((r.min.x + b.bl, r.min.y + b.bt), (r.max.x - b.br, r.max.y - b.bb));
	if(!rectok(pr))
		return;
	(rtl, rtr, rbr, rbl) := radii(b);
	(itl, itr, ibr, ibl) := (inner(rtl, b.bl, b.bt), inner(rtr, b.br, b.bt), inner(rbr, b.br, b.bb), inner(rbl, b.bl, b.bb));
	for(i := len st.shadows - 1; i >= 0; i--) {
		s := shcol(st.shadows[i], st);
		if(!s.inset || !visible(s.color))
			continue;
		sp := int s.spread;
		hr := Rect((pr.min.x + int s.x + sp, pr.min.y + int s.y + sp),
			(pr.max.x + int s.x - sp, pr.max.y + int s.y - sp));
		blur := int s.blur;
		if(blur <= 0)
			insetfill(dst, pr, hr, (itl, itr, ibr, ibl), sp, s.color);
		else {
			# the outer shadows' bands (paintshadows), turned inside out
			c := s.color;
			ca := real (c & 255) / 255.0;
			cov := array[] of {0.04, 0.11, 0.23, 0.6, 1.0};
			was := 0.0;
			for(k := 4; k >= 0; k--) {
				want := cov[4-k] * ca;
				la := 1.0;
				if(was < 1.0)
					la = 1.0 - (1.0 - want) / (1.0 - was);
				was = want;
				a := int (la * 255.0 + 0.5);
				if(a <= 0)
					continue;
				if(a > 255)
					a = 255;
				if(k == 0)
					insetfill(dst, pr, hr.inset(-blur/2), (itl, itr, ibr, ibl), sp - blur/2, (c & int 16rFFFFFF00) | a);
				else
					insetfill(dst, pr, hr.inset(blur*k/4), (itl, itr, ibr, ibl), sp + blur*k/4, (c & int 16rFFFFFF00) | a);
			}
		}
	}
}

# a corner's radius inside a border of those widths
inner(rad, w1, w2: int): int
{
	w := w1;
	if(w2 > w)
		w = w2;
	rad -= w;
	if(rad < 0)
		rad = 0;
	return rad;
}

insetfill(dst: ref Image, pr, hr: Rect, rad: (int, int, int, int), sp, c: int)
{
	(mr, ok) := dst.clipr.clip(pr);
	if(!ok || !rectok(mr))
		return;
	m := display.newimage(mr, Draw->GREY8, 0, Draw->Black);
	if(m == nil)
		return;
	(r0, r1, r2, r3) := rad;
	m.fillpath(rrect(pr, r0, r1, r2, r3), 1, display.white, (0, 0));
	if(rectok(hr))
		m.fillpath(rrect(hr, shrinkrad(r0, sp), shrinkrad(r1, sp), shrinkrad(r2, sp), shrinkrad(r3, sp)), 1, display.black, (0, 0));
	dst.draw(mr, colorimg(c), m, mr.min);
}

shrinkrad(rad, sp: int): int
{
	if(rad <= 0)
		return 0;
	if(sp < 0)
		return spreadrad(rad, -sp);	# grown as an outer shadow's corner grows (Backgrounds 3 §7.2; box-shadow-radius-001)
	rad -= sp;
	if(rad < 0)
		rad = 0;
	return rad;
}

# background-clip: text or border-area (Backgrounds 4 §2.8): the
# background is painted into a layer over the border box and comes
# through a mask, the box's text (glyphs and decorations, painted in
# white with textmask set) or the border area (the border box less
# the padding box) (clip-text-multi-line, clip-border-area-solid)
textmask: int;

# b's text into the mask m: its glyphs, and those of what in it is a
# layer of its own (clip-text-stacking-context-child)
textglyphs(m: ref Image, b: ref Box, r, lr: Rect)
{
	textmask++;
	paintcontent(m, b, r, lr, nil);
	if(!isctx(b))
		for(l := sortlayers(collectlayers(b, r.min, noclip, nil)); l != nil; l = tl l)
			paintlayer(m, hd l, lr, nil);
	textmask--;
}

maskedbackground(dst: ref Image, b: ref Box, r: Rect, ck: int)
{
	(lr, ok) := dst.clipr.clip(r);
	if(!ok || !rectok(lr))
		return;
	layer := display.newimage(lr, Draw->RGBA32, 0, Draw->Transparent);
	m := display.newimage(lr, Draw->GREY8, 0, Draw->Black);
	if(layer == nil || m == nil)
		return;
	plainbackground(layer, b, r);
	if(ck == Style->BOXborderarea)
		borderareamask(m, b, r, 1, 1);
	else {
		textglyphs(m, b, r, lr);
	}
	dst.draw(lr, layer, m, lr.min);
}

# the border area of the box r into the mask m: the box's border box
# less its padding box, the left and right sides being the box's own
# or not (a fragment of an inline box in the middle has neither)
borderareamask(m: ref Image, b: ref Box, r: Rect, left, right: int)
{
	if(left && right && (b.st.bimage == nil || b.st.bimage.src == nil)) {
		# the area the borders paint, by their styles (a double
		# border's two lines, dashes), their colours opaque
		# (Backgrounds 4 §2.3; clip-border-area-double)
		st0 := b.st;
		s2 := ref *st0;
		s2.bct = s2.bcr = s2.bcb = s2.bcl = int 16rFFFFFFFF;
		s2.bst = areastyle(s2.bst);	# (the 3D styles' shading is colour: all of their area)
		s2.bsr = areastyle(s2.bsr);
		s2.bsb = areastyle(s2.bsb);
		s2.bsl = areastyle(s2.bsl);
		b.st = s2;
		{
			paintborders(m, b, r);
		} exception {
		"*" =>
			;
		}
		b.st = st0;
		return;
	}
	(rtl, rtr, rbr, rbl) := radii(b);
	m.fillpath(rrect(r, rtl, rtr, rbr, rbl), 1, display.white, (0, 0));
	bl := b.bl;
	br := b.br;
	if(!left)
		bl = 0;
	if(!right)
		br = 0;
	pr := Rect((r.min.x + bl, r.min.y + b.bt), (r.max.x - br, r.max.y - b.bb));
	m.fillpath(rrect(pr, innerradius(rtl, bl, b.bt), innerradius(rtr, br, b.bt), innerradius(rbr, br, b.bb), innerradius(rbl, bl, b.bb)), 1, display.black, (0, 0));
}

areastyle(sty: int): int
{
	case sty {
	Style->Binset or Style->Boutset or Style->Bgroove or Style->Bridge =>
		return Style->Bsolid;
	}
	return sty;
}

# a corner's inner radius: the outer less the wider border beside it
innerradius(r, w1, w2: int): int
{
	if(w2 > w1)
		w1 = w2;
	r -= w1;
	if(r < 0)
		r = 0;
	return r;
}

# is k the box b or inside it?
within(k, b: ref Box): int
{
	for(; k != nil; k = k.parent)
		if(k == b)
			return 1;
	return 0;
}

plainbackground(dst: ref Image, b: ref Box, r: Rect)
{
	st := b.st;
	if(visible(bcolor(st, st.bgcolor))) {
		br := bgcliprect(b, r, bgclip(st), bglocal(st));
		fillboxin(dst, b, br, r, bcolor(st, st.bgcolor));	# currentcolor is the box's own colour (currentcolor-001)
	}
	if(hasradius(b) && hasimage(st)) {
		# rounded corners clip the images too (Backgrounds 3 §5.3): drawn
		# into a layer that comes through the rounded border box
		(lr, ok) := dst.clipr.clip(r);
		if(!ok || !rectok(lr))
			return;
		layer := display.newimage(lr, Draw->RGBA32, 0, Draw->Transparent);
		if(layer != nil) {
			for(i := len st.bg - 1; i >= 0; i--)
				if(st.bg[i].img != nil)
					paintbg(layer, b, r, st.bg[i]);
			(rtl, rtr, rbr, rbl) := radii(b);
			if(obscured(b) && rtl <= min(b.bt, b.bl) && rtr <= min(b.bt, b.br) && rbr <= min(b.bb, b.br) && rbl <= min(b.bb, b.bl)) {
				# an opaque border of one colour covers the background's
				# edge: under it the layer is the border's colour, so the
				# corners' blended pixels are the border's and the box's,
				# none of the images' (Chromium paints the box and its
				# border through one clip; background-image-centered-with-border-radius).
				# Only where the padding box's corners are square: the
				# border then covers all of the ring
				c := colorimg(bcolor(st, st.bct));
				layer.draw(Rect(r.min, (r.max.x, r.min.y + b.bt)), c, nil, (0, 0));
				layer.draw(Rect((r.min.x, r.max.y - b.bb), r.max), c, nil, (0, 0));
				layer.draw(Rect(r.min, (r.min.x + b.bl, r.max.y)), c, nil, (0, 0));
				layer.draw(Rect((r.max.x - b.br, r.min.y), r.max), c, nil, (0, 0));
			}
			roundeddraw(dst, lr, layer, lr.min, rrect(r, rtl, rtr, rbr, rbl));
			return;
		}
	}
	for(i := len st.bg - 1; i >= 0; i--)
		if(st.bg[i].img != nil)
			paintbg(dst, b, r, st.bg[i]);
}

# every side of b's border opaque, solid, at least 2px and of one
# colour: it hides the edge of what is under it
obscured(b: ref Box): int
{
	st := b.st;
	c := bcolor(st, st.bct);
	return obscures(b.bt, st.bst, c) && obscures(b.br, st.bsr, bcolor(st, st.bcr)) &&
		obscures(b.bb, st.bsb, bcolor(st, st.bcb)) && obscures(b.bl, st.bsl, bcolor(st, st.bcl)) &&
		bcolor(st, st.bcr) == c && bcolor(st, st.bcb) == c && bcolor(st, st.bcl) == c;
}

obscures(w, style, c: int): int
{
	return w >= 2 && style == Style->Bsolid && (c & 255) == 255;
}

# src drawn into r of dst (sp at r.min) through the path's inside
roundeddraw(dst: ref Image, r: Rect, src: ref Image, sp: Point, path: ref Path)
{
	(lr, ok) := dst.clipr.clip(r);
	if(!ok || !rectok(lr))
		return;
	m := display.newimage(lr, Draw->GREY8, 0, Draw->Black);
	if(m == nil) {
		dst.draw(r, src, nil, sp);
		return;
	}
	m.fillpath(path, 1, display.white, (0, 0));
	dst.gendraw(lr, src, sp.add(lr.min.sub(r.min)), m, lr.min);
}

# border-image (Backgrounds 3 §6): the image is cut into nine parts by
# the slices; the corners go into the corners of the border image
# area, the edges along its sides, stretched or tiled, the middle into
# the rest when fill is asked; it takes the place of the border styles
paintborderimage(dst: ref Image, b: ref Box, r: Rect): int
{
	bi := b.st.bimage;
	if(bi == nil || bi.src == nil)
		return 0;
	# outsets: the image area reaches past the border box (§6.4)
	ot := bimoutset(bi.outset[0], b.bt);
	oright := bimoutset(bi.outset[1], b.br);
	ob := bimoutset(bi.outset[2], b.bb);
	ol := bimoutset(bi.outset[3], b.bl);
	area := Rect((r.min.x - ol, r.min.y - ot), (r.max.x + oright, r.max.y + ob));
	img: ref Image;
	u := bgurl(bi.src);
	if(u == nil) {
		# a gradient: it has no size of its own, so it is the area's
		# (border-image-outset-003)
		if(bi.src.kind != Css->Kfunction || !rectok(area))
			return 0;
		img = display.newimage(Rect((0, 0), (area.dx(), area.dy())), Draw->RGBA32, 0, Draw->Transparent);
		if(img == nil)
			return 0;
		paintgradient(img, b, img.r, ref Style->Bg(bi.src, Style->Rrepeat, Style->Rrepeat, Style->Len(Style->Lpx, 0.0, 0.0, nil), Style->Len(Style->Lpx, 0.0, 0.0, nil),
			Style->Len(Style->Lauto, 0.0, 0.0, nil), Style->Len(Style->Lauto, 0.0, 0.0, nil), Style->BOXborder, Style->BOXpadding, 0, 0));
	} else if((svg := bgsvgof(u)) != nil) {
		# an SVG at its own size, or the area's where it has none
		# (border-image-image-type-001)
		(siw, sih, sratio, nil, nil) := svgintrinsic(svg);
		if(siw < 0 && sih < 0) {
			siw = area.dx();
			sih = area.dy();
			if(sratio > 0.0)
				sih = ir(real siw / sratio);
		} else if(siw < 0) {
			siw = area.dx();
			if(sratio > 0.0)
				siw = ir(real sih * sratio);
		} else if(sih < 0) {
			sih = area.dy();
			if(sratio > 0.0)
				sih = ir(real siw / sratio);
		}
		if(siw > 0 && sih > 0)
			img = svgraster(u, svg, siw, sih);
	} else
		img = urlimage(u, b.st);
	if(img == nil)
		return 0;
	iw := img.r.dx();
	ih := img.r.dy();
	if(iw <= 0 || ih <= 0)
		return 0;
	# slices: numbers are pixels of the image, percentages of it; two
	# that overlap are scaled down together, to whole pixels rounded
	# up, so that a 1 by 1 image sliced at 100% still has its corners
	# (§6.2; border-image-006)
	st := slicev(bi.slice[0], ih);
	sr := slicev(bi.slice[1], iw);
	sb := slicev(bi.slice[2], ih);
	sl := slicev(bi.slice[3], iw);
	if(st + sb > ih) {
		f := real ih / real (st + sb);
		st = ceil(real st * f);
		sb = ceil(real sb * f);
	}
	if(sl + sr > iw) {
		f := real iw / real (sl + sr);
		sl = ceil(real sl * f);
		sr = ceil(real sr * f);
	}
	# widths: a number is that many border widths, auto the slice, else
	# a length or a percentage of the border box; too wide, they are
	# scaled down together (§6.3)
	wt := bimwidth(bi.width[0], b.bt, st, r.dy());
	wr := bimwidth(bi.width[1], b.br, sr, r.dx());
	wb := bimwidth(bi.width[2], b.bb, sb, r.dy());
	wl := bimwidth(bi.width[3], b.bl, sl, r.dx());
	f := 1.0;
	if(wl + wr > area.dx() && wl + wr > 0)
		f = real area.dx() / real (wl + wr);
	if(wt + wb > area.dy() && wt + wb > 0)
		f = minf(f, real area.dy() / real (wt + wb));
	if(f < 1.0) {
		wt = ir(real wt * f);
		wr = ir(real wr * f);
		wb = ir(real wb * f);
		wl = ir(real wl * f);
	}
	oclip := dst.clipr;
	(cr, ok) := oclip.clip(area);
	if(!ok)
		return 1;
	dst.clipr = cr;
	(x0, y0, x1, y1) := (area.min.x, area.min.y, area.max.x, area.max.y);
	S := Style->BIstretch;
	bimpart(dst, img, Rect((0, 0), (sl, st)), Rect((x0, y0), (x0 + wl, y0 + wt)), S, S, 0.0, 0.0);
	bimpart(dst, img, Rect((iw - sr, 0), (iw, st)), Rect((x1 - wr, y0), (x1, y0 + wt)), S, S, 0.0, 0.0);
	bimpart(dst, img, Rect((iw - sr, ih - sb), (iw, ih)), Rect((x1 - wr, y1 - wb), (x1, y1)), S, S, 0.0, 0.0);
	bimpart(dst, img, Rect((0, ih - sb), (sl, ih)), Rect((x0, y1 - wb), (x0 + wl, y1)), S, S, 0.0, 0.0);
	bimpart(dst, img, Rect((sl, 0), (iw - sr, st)), Rect((x0 + wl, y0), (x1 - wr, y0 + wt)), bi.repx, S, 0.0, 0.0);
	bimpart(dst, img, Rect((sl, ih - sb), (iw - sr, ih)), Rect((x0 + wl, y1 - wb), (x1 - wr, y1)), bi.repx, S, 0.0, 0.0);
	bimpart(dst, img, Rect((0, st), (sl, ih - sb)), Rect((x0, y0 + wt), (x0 + wl, y1 - wb)), S, bi.repy, 0.0, 0.0);
	bimpart(dst, img, Rect((iw - sr, st), (iw, ih - sb)), Rect((x1 - wr, y0 + wt), (x1, y1 - wb)), S, bi.repy, 0.0, 0.0);
	if(bi.fill) {
		# the middle is scaled as the top and left edges are (§6.5)
		fx := 1.0;
		if(st > 0)
			fx = real wt / real st;
		else if(sb > 0)
			fx = real wb / real sb;
		fy := 1.0;
		if(sl > 0)
			fy = real wl / real sl;
		else if(sr > 0)
			fy = real wr / real sr;
		bimpart(dst, img, Rect((sl, st), (iw - sr, ih - sb)), Rect((x0 + wl, y0 + wt), (x1 - wr, y1 - wb)), bi.repx, bi.repy, fx, fy);
	}
	dst.clipr = oclip;
	return 1;
}

ceil(x: real): int
{
	n := int x;	# to the nearest
	if(real n < x)
		n++;
	return n;
}

slicev(l: Style->Len, size: int): int
{
	v := ir(l.px + l.pct * real size / 100.0);
	if(v < 0)
		v = 0;
	if(v > size)
		v = size;
	return v;
}

bimwidth(l: Style->Len, bw, slice, box: int): int
{
	case l.kind {
	Style->Lnum =>	return ir(l.px * real bw);
	Style->Lauto =>	return slice;
	}
	return ir(l.resolve(real box));
}

bimoutset(l: Style->Len, bw: int): int
{
	if(l.kind == Style->Lnum)
		return ir(l.px * real bw);
	return ir(l.px);
}

# One part: the slice src of img into the region dr, along each axis
# stretched to the region or tiled at the tile size (an edge's is
# scaled with its thickness, the middle's given) repeated from the
# centre, rounded to whole tiles, or spaced with the room left shared
# around them (§6.5).
bimpart(dst, img: ref Image, src, dr: Rect, repx, repy: int, fx, fy: real)
{
	sw := src.dx();
	sh := src.dy();
	dw := dr.dx();
	dh := dr.dy();
	if(sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0)
		return;
	tw := dw;
	th := dh;
	if(repx != Style->BIstretch) {
		if(fx > 0.0)
			tw = ir(real sw * fx);
		else
			tw = ir(real sw * real dh / real sh);
	}
	if(repy != Style->BIstretch) {
		if(fy > 0.0)
			th = ir(real sh * fy);
		else
			th = ir(real sh * real dw / real sw);
	}
	sub := subimage(img, src);
	if(sub == nil)
		return;
	oclip := dst.clipr;
	(cr, ok) := oclip.clip(dr);
	if(!ok)
		return;
	dst.clipr = cr;
	for(yl := bimplaces(repy, dr.min.y, dh, th); yl != nil; yl = tl yl) {
		(y, h) := hd yl;
		for(xl := bimplaces(repx, dr.min.x, dw, tw); xl != nil; xl = tl xl) {
			(x, w) := hd xl;
			t := scale(sub, w, h);
			if(t != nil)
				dst.draw(Rect((x, y), (x + w, y + h)), t, nil, t.r.min);
		}
	}
	dst.clipr = oclip;
}

# the tiles along one axis of a part: (start, size) each
bimplaces(rep, x0, dw, tw: int): list of (int, int)
{
	l: list of (int, int);
	case rep {
	Style->BIrepeat =>
		if(tw <= 0)
			return nil;
		start := x0 + (dw - tw)/2;
		while(start > x0)
			start -= tw;
		for(x := start; x < x0 + dw; x += tw)
			l = (x, tw) :: l;
	Style->BIround =>
		if(tw <= 0)
			return nil;
		n := nearest(real dw / real tw);
		if(n < 1)
			n = 1;
		for(i := n - 1; i >= 0; i--) {
			a := x0 + ir(real i * real dw / real n);
			e := x0 + ir(real (i + 1) * real dw / real n);
			l = (a, e - a) :: l;
		}
	Style->BIspace =>
		if(tw <= 0)
			return nil;
		n := dw / tw;
		if(n == 0)
			return nil;
		gap := real (dw - n*tw) / real (n + 1);
		for(i := n - 1; i >= 0; i--)
			l = (x0 + ir(real (i + 1) * gap + real (i * tw)), tw) :: l;
	* =>
		return (x0, dw) :: nil;
	}
	return l;
}

# the part of an image within sr, as an image of its own (kept, as
# the border image is drawn at every paint)
subimages: list of (ref Image, Rect, ref Image);

subimage(img: ref Image, sr: Rect): ref Image
{
	for(l := subimages; l != nil; l = tl l) {
		(si, r, d) := hd l;
		if(si == img && r.eq(sr))
			return d;
	}
	d := display.newimage(Rect((0, 0), (sr.dx(), sr.dy())), img.chans, 0, Draw->Transparent);
	if(d == nil)
		return nil;
	d.draw(d.r, img, nil, sr.min);
	if(len subimages >= 32)
		subimages = nil;
	subimages = (img, sr, d) :: subimages;
	return d;
}

# an outer shadow shows only outside the border box (Backgrounds 3
# §7.1): it goes through a mask with the box cleared from it, so that
# a box without a background of its own shows nothing of it inside
# (slice-inline-fragmentation-001)
shadowfill(dst: ref Image, b: ref Box, sr, r: Rect, c: int)
{
	if(!rectok(sr))
		return;
	(mr, ok) := dst.clipr.clip(sr);
	if(!ok || !rectok(mr))
		return;
	(rtl, rtr, rbr, rbl) := radii(b);
	m := display.newimage(mr, Draw->GREY8, 0, Draw->Black);
	if(m == nil)
		return;
	# the shadow's corners are the box's grown by the spread, a radius
	# smaller than the spread by less (Backgrounds 3 §7.2; css-box-shadow-001)
	d := (sr.dx() - r.dx()) / 2;
	# a radius that rounds the whole of a side (50%) keeps the shape
	# whatever the spread (csswg-drafts#7103; box-shadow-border-radius-001)
	half := min(r.dx(), r.dy()) / 2;
	m.fillpath(rrect(sr, spreadrad1(rtl, d, half), spreadrad1(rtr, d, half), spreadrad1(rbr, d, half), spreadrad1(rbl, d, half)), 1, display.white, (0, 0));
	m.fillpath(rrect(r, rtl, rtr, rbr, rbl), 1, display.black, (0, 0));
	dst.draw(mr, colorimg(c), m, mr.min);
}

spreadrad1(r, d, half: int): int
{
	if(r > 0 && d > 0 && half > 0 && r >= half)
		return r + d;
	return spreadrad(r, d);
}

spreadrad(r, d: int): int
{
	if(r <= 0 || d == 0)
		return r;
	if(d < 0) {
		if(r + d < 0)
			return 0;
		return r + d;
	}
	q := real r / real d;
	if(q >= 1.0)
		return r + d;
	q -= 1.0;
	return ir(real r + real d * (1.0 + q*q*q));
}

# a scroll container's background attached to its contents
# (background-attachment: local): its padding box as the contents
# scroll it, the scrollable overflow's size at least
localpad(b: ref Box, r: Rect): (Rect, int)
{
	if(!isscroller(b) || b.kind == Kinline)
		return (r, 0);
	(sx, sy, cw, ch, sw, sh) := scrollof(b);
	if(sw < cw)
		sw = cw;
	if(sh < ch)
		sh = ch;
	(lx, ly) := scrollback(b);
	o := Point(r.min.x + b.bl + lx - sx, r.min.y + b.bt + ly - sy);
	return (Rect(o, o.add((sw, sh))), 1);
}

# the rectangle a layer of b's background with clip ck shows in
# (r b's border box)
bgcliprect(b: ref Box, r: Rect, ck, local: int): Rect
{
	pad := Rect((r.min.x + b.bl, r.min.y + b.bt), (r.max.x - b.br, r.max.y - b.bb));
	if(local && ck == Style->BOXborder && isscroller(b) && b.kind != Kinline)
		return pad;	# the background is the contents', inside the borders (attachment-local-clipping-color-1)
	if(local && ck == Style->BOXcontent) {
		(sp, ok) := localpad(b, r);
		if(ok) {
			c := Rect((sp.min.x + b.pl, sp.min.y + b.pt), (sp.max.x - b.pr, sp.max.y - b.pb));
			(c, nil) = c.clip(pad);
			return c;
		}
	}
	case ck {
	Style->BOXpadding =>
		return pad;
	Style->BOXcontent =>
		return Rect((pad.min.x + b.pl, pad.min.y + b.pt), (pad.max.x - b.pr, pad.max.y - b.pb));
	}
	return r;
}

bglocal(st: ref St): int
{
	return st.bg != nil && len st.bg > 0 && st.bg[len st.bg - 1].attlocal;
}

bgclip(st: ref St): int
{
	if(st.bg != nil && len st.bg > 0)
		return st.bg[len st.bg - 1].clip;
	return Style->BOXborder;
}

radii(b: ref Box): (int, int, int, int)
{
	st := b.st;
	r := (res(st.rtl, b.w), res(st.rtr, b.w), res(st.rbr, b.w), res(st.rbl, b.w));
	if(r.t0 == 0 && r.t1 == 0 && r.t2 == 0 && r.t3 == 0 && (n := nativelook(b)) > 0)
		return (n, n, n, n);
	# none larger than the box: they are scaled down to fit it anyway
	# (Backgrounds 3 §5.5), and two of 2147483647px (calc(infinity *
	# 1px) as a minifier writes it: nodejs.org's) summed past an int,
	# the scale went negative and the path past what the draw device
	# takes, and the whole page was left unpainted
	m := b.w + b.h;
	if(m < 1)
		m = 1;
	return (radclamp(r.t0, m), radclamp(r.t1, m), radclamp(r.t2, m), radclamp(r.t3, m));
}

radclamp(r, m: int): int
{
	if(r > m)
		return m;
	if(r < 0)
		return 0;
	return r;
}

# A form control drawn as browsers draw their own (appearance: auto):
# slightly rounded, but only while it has the border the UA sheet gives
# it, 1px #767676 on every side.  The rounding is not a border-radius in
# the sheet: browsers drop their own look once a page styles the border
# or background, and a border-radius would outlive that.  The radius in
# pixels, 0 when the box is not such a control.
nativelook(b: ref Box): int
{
	st := b.st;
	if(b.node == 0 || curdoc == nil || !st.appearance)
		return 0;
	if(b.bt != 1 || b.br != 1 || b.bb != 1 || b.bl != 1)
		return 0;
	grey := int 16r767676FF;
	if(st.bct != grey || st.bcr != grey || st.bcb != grey || st.bcl != grey ||
	   st.bst != Style->Bsolid || st.bsr != Style->Bsolid || st.bsb != Style->Bsolid || st.bsl != Style->Bsolid)
		return 0;
	if(st.appearance == 2)
		return 3;	# a ::scroll-button()
	nd := curdoc.nodes[b.node];
	if(nd.ns != Dom->HTML)
		return 0;
	case nd.tag {
	Dom->Tbutton or Dom->Tselect =>
		return 3;
	Dom->Ttextarea =>
		return 2;
	Dom->Tinput =>
		case lower(curdoc.attr(b.node, "type")) {
		"submit" or "reset" or "button" =>
			return 3;
		"checkbox" or "radio" or "image" or "hidden" =>
			return 0;
		}
		return 2;
	}
	return 0;
}

hasradius(b: ref Box): int
{
	(a, c, d, e) := radii(b);
	return a > 0 || c > 0 || d > 0 || e > 0;
}

fillbox(dst: ref Image, b: ref Box, r: Rect, c: int)
{
	if(!rectok(r))
		return;
	if(hasradius(b)) {
		(rtl, rtr, rbr, rbl) := radii(b);
		dst.fillpath(rrect(r, rtl, rtr, rbr, rbl), ~0, colorimg(c), (0, 0));
	} else
		dst.draw(r, colorimg(c), nil, (0, 0));
}

# fill r, inside the border box bb: its corners are the border box's
# radii less how far r is inset there, each side's own (Backgrounds 3
# §5.2: the padding and content edges' curves; clip-rounded-corner)
fillboxin(dst: ref Image, b: ref Box, r, bb: Rect, c: int)
{
	if(!rectok(r) || !hasradius(b) || r.eq(bb)) {
		fillbox(dst, b, r, c);
		return;
	}
	(rtl, rtr, rbr, rbl) := radii(b);
	(l, t, rr, bo) := (r.min.x - bb.min.x, r.min.y - bb.min.y, bb.max.x - r.max.x, bb.max.y - r.max.y);
	# overlapping radii are scaled on the border box first
	(w, h) := (bb.dx(), bb.dy());
	f := 1.0;
	f = minf(f, real w / real nz1(rtl + rtr));
	f = minf(f, real w / real nz1(rbl + rbr));
	f = minf(f, real h / real nz1(rtl + rbl));
	f = minf(f, real h / real nz1(rtr + rbr));
	x := array[] of {maxf(0.0, real rtl*f - real l), maxf(0.0, real rtr*f - real rr), maxf(0.0, real rbr*f - real rr), maxf(0.0, real rbl*f - real l)};
	y := array[] of {maxf(0.0, real rtl*f - real t), maxf(0.0, real rtr*f - real t), maxf(0.0, real rbr*f - real bo), maxf(0.0, real rbl*f - real bo)};
	(iw, ih) := (real r.dx() + 0.5, real r.dy() + 0.5);
	if(x[0] + x[1] > iw || x[3] + x[2] > iw || y[0] + y[3] > ih || y[1] + y[2] > ih) {
		fillbox(dst, b, r, c);	# corners that overlap in it: as before (background-clip-content-box-with-border-radius-002)
		return;
	}
	dst.fillpath(erect(r, x, y), ~0, colorimg(c), (0, 0));
}

# a rectangle whose corners (top left, top right, bottom right,
# bottom left) are quarter ellipses of radii x[i], y[i]
erect(r: Rect, x, y: array of real): ref Path
{
	p := Path.new();
	x0 := real r.min.x;
	y0 := real r.min.y;
	x1 := real r.max.x;
	y1 := real r.max.y;
	p.moveto(x0 + x[0], y0);
	p.lineto(x1 - x[1], y0);
	if(x[1] > 0.0 && y[1] > 0.0)
		p.curveto(x1 - x[1] + x[1]*K, y0, x1, y0 + y[1] - y[1]*K, x1, y0 + y[1]);
	else
		p.lineto(x1, y0);
	p.lineto(x1, y1 - y[2]);
	if(x[2] > 0.0 && y[2] > 0.0)
		p.curveto(x1, y1 - y[2] + y[2]*K, x1 - x[2] + x[2]*K, y1, x1 - x[2], y1);
	else
		p.lineto(x1, y1);
	p.lineto(x0 + x[3], y1);
	if(x[3] > 0.0 && y[3] > 0.0)
		p.curveto(x0 + x[3] - x[3]*K, y1, x0, y1 - y[3] + y[3]*K, x0, y1 - y[3]);
	else
		p.lineto(x0, y1);
	p.lineto(x0, y0 + y[0]);
	if(x[0] > 0.0 && y[0] > 0.0)
		p.curveto(x0, y0 + y[0] - y[0]*K, x0 + x[0] - x[0]*K, y0, x0 + x[0], y0);
	else
		p.lineto(x0, y0);
	p.close();
	return p;
}

K: con 0.5522847498;	# cubic approximation of a quarter circle

# a rounded rectangle path
rrect(r: Rect, rtl, rtr, rbr, rbl: int): ref Path
{
	return addrrect(Path.new(), r, rtl, rtr, rbr, rbl);
}

addrrect(p: ref Path, r: Rect, rtl, rtr, rbr, rbl: int): ref Path
{
	w := r.dx();
	h := r.dy();
	# scale radii down if they overlap (CSS Backgrounds 3 §5.5)
	f := 1.0;
	f = minf(f, real w / real nz1(rtl + rtr));
	f = minf(f, real w / real nz1(rbl + rbr));
	f = minf(f, real h / real nz1(rtl + rbl));
	f = minf(f, real h / real nz1(rtr + rbr));
	x0 := real r.min.x;
	y0 := real r.min.y;
	x1 := real r.max.x;
	y1 := real r.max.y;
	a := real rtl * f;
	bb := real rtr * f;
	c := real rbr * f;
	d := real rbl * f;
	p.moveto(x0 + a, y0);
	p.lineto(x1 - bb, y0);
	if(bb > 0.0)
		p.curveto(x1 - bb + bb*K, y0, x1, y0 + bb - bb*K, x1, y0 + bb);
	p.lineto(x1, y1 - c);
	if(c > 0.0)
		p.curveto(x1, y1 - c + c*K, x1 - c + c*K, y1, x1 - c, y1);
	p.lineto(x0 + d, y1);
	if(d > 0.0)
		p.curveto(x0 + d - d*K, y1, x0, y1 - d + d*K, x0, y1 - d);
	p.lineto(x0, y0 + a);
	if(a > 0.0)
		p.curveto(x0, y0 + a - a*K, x0 + a - a*K, y0, x0 + a, y0);
	p.close();
	return p;
}

nz1(x: int): int
{
	if(x <= 0)
		return 1;
	return x;
}

maxf(a, b: real): real
{
	if(a > b)
		return a;
	return b;
}

minf(a, b: real): real
{
	if(b < a)
		return b;
	return a;
}

paintborders(dst: ref Image, b: ref Box, r: Rect)
{
	st := b.st;
	if(paintborderimage(dst, b, r))
		return;
	if(b.bt == 0 && b.br == 0 && b.bb == 0 && b.bl == 0)
		return;
	c := onesolid(b);
	if(b.bt == b.br && b.bt == b.bb && b.bt == b.bl && st.bct == st.bcr && st.bct == st.bcb && st.bct == st.bcl)
		c = st.bct;	# (uniform, in any style: as a solid one)
	if(hasradius(b) && c != 0) {
		# a rounded border of one colour: outer path minus inner path,
		# the inner corners' radii less the widths beside them
		(rtl, rtr, rbr, rbl) := radii(b);
		p := rrect(r, rtl, rtr, rbr, rbl);
		irect := Rect((r.min.x + b.bl, r.min.y + b.bt), (r.max.x - b.br, r.max.y - b.bb));
		if(rectok(irect))
			addrrect(p, irect, nz(rtl - max(b.bt, b.bl)), nz(rtr - max(b.bt, b.br)), nz(rbr - max(b.bb, b.br)), nz(rbl - max(b.bb, b.bl)));
		if(visible(c))
			dst.fillpath(p, 1, colorimg(c), (0, 0));
		return;
	}
	# solid sides are trapezoids, meeting their neighbours on the
	# diagonal through each corner (CSS Backgrounds 3 §4.4): that is
	# what makes a border's corners, and border triangles, look right
	(x0, y0, x1, y1) := (r.min.x, r.min.y, r.max.x, r.max.y);
	(ix0, iy0, ix1, iy1) := (x0 + b.bl, y0 + b.bt, x1 - b.br, y1 - b.bb);
	if(!trapside(dst, array[] of {Point(x0, y0), Point(x1, y0), Point(ix1, iy0), Point(ix0, iy0)}, b.bt, st.bct, st.bst, 1))
		side(dst, Rect(r.min, (r.max.x, r.min.y + b.bt)), b.bt, st.bct, st.bst, 0, 1);
	if(!trapside(dst, array[] of {Point(x0, y1), Point(x1, y1), Point(ix1, iy1), Point(ix0, iy1)}, b.bb, st.bcb, st.bsb, 0))
		side(dst, Rect((r.min.x, r.max.y - b.bb), r.max), b.bb, st.bcb, st.bsb, 0, 0);
	if(!trapside(dst, array[] of {Point(x0, y0), Point(x0, y1), Point(ix0, iy1), Point(ix0, iy0)}, b.bl, st.bcl, st.bsl, 1))
		side(dst, Rect((r.min.x, r.min.y + b.bt), (r.min.x + b.bl, r.max.y - b.bb)), b.bl, st.bcl, st.bsl, 1, 1);
	if(!trapside(dst, array[] of {Point(x1, y0), Point(x1, y1), Point(ix1, iy1), Point(ix1, iy0)}, b.br, st.bcr, st.bsr, 0))
		side(dst, Rect((r.max.x - b.br, r.min.y + b.bt), (r.max.x, r.max.y - b.bb)), b.br, st.bcr, st.bsr, 1, 0);
}

# the one colour of a border whose sides that show are all solid and
# that colour; 0 if they differ (a transparent colour is not 0: its
# alpha is)
onesolid(b: ref Box): int
{
	st := b.st;
	c := 0;
	ws := array[] of {b.bt, b.br, b.bb, b.bl};
	cs := array[] of {st.bct, st.bcr, st.bcb, st.bcl};
	ss := array[] of {st.bst, st.bsr, st.bsb, st.bsl};
	for(i := 0; i < 4; i++) {
		if(ws[i] <= 0 || ss[i] == Style->Bnone || ss[i] == Style->Bhidden)
			continue;
		if(ss[i] != Style->Bsolid || c != 0 && cs[i] != c)
			return 0;
		c = cs[i];
	}
	return c;
}

# A side in a style drawn as one colour, as a polygon; 0 for the
# patterned styles, which side draws.  pts: the outer edge's two
# corners, then the inner edge's, the second's first.  A groove is
# an inset outer half and an outset inner one; a ridge the reverse
# (as Chromium draws them: groove-default)
trapside(dst: ref Image, pts: array of Point, w, c, sty, topleft: int): int
{
	case sty {
	Style->Bdotted or Style->Bdashed or Style->Bdouble =>
		return 0;
	Style->Bnone or Style->Bhidden =>
		return 1;
	Style->Bgroove or Style->Bridge =>
		if(w <= 0)
			return 1;
		(s1, s2) := (Style->Binset, Style->Boutset);
		if(sty == Style->Bridge)
			(s1, s2) = (s2, s1);
		m1 := pts[0].add(pts[3]).div(2);
		m2 := pts[1].add(pts[2]).div(2);
		trapside(dst, array[] of {pts[0], pts[1], m2, m1}, w, c, s1, topleft);
		trapside(dst, array[] of {m1, m2, pts[2], pts[3]}, w, c, s2, topleft);
		return 1;
	Style->Binset or Style->Boutset =>
		c = bevel(c, sty, topleft);
	}
	if(w <= 0 || !visible(c))
		return 1;
	dst.fillpoly(pts, ~0, colorimg(c), (0, 0));
	return 1;
}

# an inset or outset side's colour: the top and left of an inset
# darker, the bottom and right lighter, an outset the reverse, as
# Chromium has them (CalculateBorderStyleColor; Color::Dark, Light)
bevel(c, sty, topleft: int): int
{
	if(topleft == (sty == Style->Binset)) {
		if(cdiff2(c, 0) > cdiff2(c, 16r20))
			return cdark(c);
	} else if(cdiff2(c, 255) > cdiff2(c, 16rEB))
		return clight(c);
	return c;
}

# the squared distance of c from the grey g
cdiff2(c, g: int): int
{
	dr := ((c >> 24) & 255) - g;
	dg := ((c >> 16) & 255) - g;
	db := ((c >> 8) & 255) - g;
	return dr*dr + dg*dg + db*db;
}

cscale(c: int, m: real): int
{
	m *= 255.99 / 255.0;	# as Chromium's float channels scale back
	r := int (real ((c >> 24) & 255) * m - 0.5);
	g := int (real ((c >> 16) & 255) * m - 0.5);
	b := int (real ((c >> 8) & 255) * m - 0.5);
	if(r < 0) r = 0;
	if(g < 0) g = 0;
	if(b < 0) b = 0;
	if(r > 255) r = 255;
	if(g > 255) g = 255;
	if(b > 255) b = 255;
	return (r << 24) | (g << 16) | (b << 8) | (c & 255);
}

cmaxv(c: int): real
{
	v := (c >> 24) & 255;
	if((c >> 16) & 255 > v)
		v = (c >> 16) & 255;
	if((c >> 8) & 255 > v)
		v = (c >> 8) & 255;
	return real v / 255.0;
}

cdark(c: int): int
{
	if(cdiff2(c, 255) == 0)
		return (16rABABAB << 8) | (c & 255);
	v := cmaxv(c);
	if(v == 0.0)
		return c;
	return cscale(c, rmax(0.0, (v - 0.33) / v));
}

clight(c: int): int
{
	v := cmaxv(c);
	if(v == 0.0)
		return (16r545454 << 8) | (c & 255);
	return cscale(c, minf(1.0, v + 0.33) / v);
}

# One border side as a rectangle, in its style.
# vert: a left/right side; topleft: the top or left side (for 3-D styles)
side(dst: ref Image, r: Rect, w, c, sty, vert, topleft: int)
{
	if(w <= 0 || !rectok(r) || !visible(c))
		return;
	case sty {
	Style->Bnone or Style->Bhidden =>
		return;
	Style->Bdotted or Style->Bdashed =>
		seg := w;
		if(sty == Style->Bdashed)
			seg = 3*w;
		img := colorimg(c);
		if(vert) {
			for(y := r.min.y; y < r.max.y; y += 2*seg)
				dst.draw(Rect((r.min.x, y), (r.max.x, min(y + seg, r.max.y))), img, nil, (0, 0));
		} else {
			for(x := r.min.x; x < r.max.x; x += 2*seg)
				dst.draw(Rect((x, r.min.y), (min(x + seg, r.max.x), r.max.y)), img, nil, (0, 0));
		}
		return;
	Style->Bdouble =>
		if(w >= 3) {
			t := (w + 1)/3;
			img := colorimg(c);
			if(vert) {
				dst.draw(Rect(r.min, (r.min.x + t, r.max.y)), img, nil, (0, 0));
				dst.draw(Rect((r.max.x - t, r.min.y), r.max), img, nil, (0, 0));
			} else {
				dst.draw(Rect(r.min, (r.max.x, r.min.y + t)), img, nil, (0, 0));
				dst.draw(Rect((r.min.x, r.max.y - t), r.max), img, nil, (0, 0));
			}
			return;
		}
	Style->Bgroove or Style->Bridge =>
		(s1, s2) := (Style->Binset, Style->Boutset);
		if(sty == Style->Bridge)
			(s1, s2) = (s2, s1);
		# the outer half, then the inner
		o := r;
		i := r;
		if(vert && topleft) {
			o.max.x = r.min.x + (w+1)/2;
			i.min.x = o.max.x;
		} else if(vert) {
			o.min.x = r.max.x - (w+1)/2;
			i.max.x = o.min.x;
		} else if(topleft) {
			o.max.y = r.min.y + (w+1)/2;
			i.min.y = o.max.y;
		} else {
			o.min.y = r.max.y - (w+1)/2;
			i.max.y = o.min.y;
		}
		side(dst, o, w, c, s1, vert, topleft);
		side(dst, i, w, c, s2, vert, topleft);
		return;
	Style->Binset or Style->Boutset =>
		c = bevel(c, sty, topleft);
	}
	dst.draw(r, colorimg(c), nil, (0, 0));
}

min(a, b: int): int
{
	if(a < b)
		return a;
	return b;
}

edge(dst: ref Image, r: Rect, w, c, sty: int)
{
	side(dst, Rect(r.min, (r.max.x, r.min.y + w)), w, c, sty, 0, 1);
	side(dst, Rect((r.min.x, r.max.y - w), r.max), w, c, sty, 0, 0);
	side(dst, Rect((r.min.x, r.min.y + w), (r.min.x + w, r.max.y - w)), w, c, sty, 1, 1);
	side(dst, Rect((r.max.x - w, r.min.y + w), (r.max.x, r.max.y - w)), w, c, sty, 1, 0);
}

# ---- background images ----

bgimages: list of (string, ref Image);

setbgimage(url: string, img: ref Image)
{
	for(l := bgimages; l != nil; l = tl l)
		if((hd l).t0 == url)
			return;
	bgimages = (url, img) :: bgimages;
}

# the image at u, for a box of style st: as stored, under
# image-orientation: none, if its EXIF orientation turned it
urlimage(u: string, st: ref St): ref Image
{
	l: list of (string, ref Image);
	if(st.imgorient == 1)
		for(l = bgimages; l != nil; l = tl l)
			if((hd l).t0 == RAW + u)
				return (hd l).t1;
	for(l = bgimages; l != nil; l = tl l)
		if((hd l).t0 == u)
			return (hd l).t1;
	return nil;
}

RAW: con "\u0000raw ";	# the key of an image as stored, before the URL

clearbgimages()
{
	bgimages = nil;
	bgsvgs = nil;
	svgrasters = nil;
}

# SVG background images: their source, drawn again at each size they
# are shown at rather than scaled (background-size-vector-*)
bgsvgs: list of (string, array of byte);
svgrasters: list of (string, int, int, ref Image);

setbgsvg(url: string, data: array of byte)
{
	for(l := bgsvgs; l != nil; l = tl l)
		if((hd l).t0 == url)
			return;
	bgsvgs = (url, data) :: bgsvgs;
}

bgsvgof(url: string): array of byte
{
	for(l := bgsvgs; l != nil; l = tl l)
		if((hd l).t0 == url)
			return (hd l).t1;
	return nil;
}

svgraster(url: string, data: array of byte, w, h: int): ref Image
{
	for(l := svgrasters; l != nil; l = tl l) {
		(cu, cw, ch, ci) := hd l;
		if(cu == url && cw == w && ch == h)
			return ci;
	}
	if(readsvg == nil) {
		bufio = load Bufio Bufio->PATH;
		readsvg = load RImagefile RImagefile->READSVGPATH;
		imageremap = load Imageremap Imageremap->PATH;
		if(bufio == nil || readsvg == nil || imageremap == nil) {
			readsvg = nil;
			return nil;
		}
		readsvg->init(bufio);
		imageremap->init(display);
	}
	raw: ref RImagefile->Rawimage;
	err: string;
	{
		(raw, err) = readsvg->read(bufio->aopen(svgresize(data, w, h)));
	} exception e {
	"*" =>
		err = e;	# a picture that cannot be drawn costs itself, not the page's paint
	}
	if(raw == nil || err != nil)
		return nil;
	(img, nil) := imageremap->remap(raw, display, 0);
	if(img == nil)
		return nil;
	if(len svgrasters > 64)
		svgrasters = nil;
	svgrasters = (url, w, h, img) :: svgrasters;
	return img;
}

# the root <svg> tag's text (between "<svg" and ">") and where it lies
svgroot(s: string): (int, int)
{
	i := 0;
	for(;;) {
		i = strindex(s, "<svg", i);
		if(i < 0 || i + 4 >= len s)
			return (-1, -1);
		c := s[i+4];
		if(c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '>' || c == '/')
			break;
		i += 4;
	}
	e := strindex(s, ">", i);
	if(e < 0)
		return (-1, -1);
	return (i, e);
}

# The SVG with its root element's size set to w by h: the content is
# then drawn to fit, through a viewBox; one made from the old size if it
# had none, and then stretched to fill, as Chrome draws an SVG with no
# viewBox in a box not its shape (a raster's fill)
svgresize(data: array of byte, w, h: int): array of byte
{
	s := string data;
	(i, e) := svgroot(s);
	if(i < 0)
		return data;
	tag := s[i+4:e];
	ow, oh: string;
	(tag, ow) = dropattr(tag, "width");
	(tag, oh) = dropattr(tag, "height");
	vb := "";
	if(strindex(tag, "viewBox", 0) < 0 && strindex(tag, "viewbox", 0) < 0) {
		# "65px" converts as 65; a percentage gives no box to fit
		if(svglen(ow) > 0 && svglen(oh) > 0) {
			(tag, nil) = dropattr(tag, "preserveAspectRatio");
			vb = sys->sprint(" viewBox=\"0 0 %d %d\" preserveAspectRatio=\"none\"", svglen(ow), svglen(oh));
		}
	} else if(strindex(tag, "preserveAspectRatio", 0) < 0) {
		# drawn at its ratio's size rounded to whole pixels: filled,
		# as the rounded box is, not left a sliver short of an edge
		# (background-intrinsic-004)
		(nil, vs) := dropattr(tag, "viewBox");
		if(vs == nil)
			(nil, vs) = dropattr(tag, "viewbox");
		if((vbx := viewbox(vs)) != nil && vbx[2] > 0.0 && vbx[3] > 0.0) {
			d := real w - real h * vbx[2] / vbx[3];
			dh := real h - real w * vbx[3] / vbx[2];	# (or its height rounded: image-fractional-height-with-wide-aspect-ratio)
			if(d != 0.0 && (d > -1.0 && d < 1.0 || dh > -1.0 && dh < 1.0))
				vb = " preserveAspectRatio=\"none\"";
		}
	}
	n := s[0:i] + sys->sprint("<svg width=\"%d\" height=\"%d\"%s", w, h, vb) + tag + s[e:];
	return array of byte n;
}

# An SVG's intrinsic width and height (-1: none; a percentage is none)
# and ratio (0: none): the root's width and height, the ratio theirs
# when both are there, else the viewBox's (SVG 2 §8.6, Images 3 §4.1).
svgintrinsic(data: array of byte): (int, int, real, real, real)
{
	s := string data;
	(i, e) := svgroot(s);
	if(i < 0)
		return (-1, -1, 0.0, 0.0, 0.0);
	tag := s[i+4:e];
	(nil, ws) := dropattr(tag, "width");
	(nil, hs) := dropattr(tag, "height");
	(nil, vs) := dropattr(tag, "viewBox");
	iw := svglen(ws);
	ih := svglen(hs);
	ratio := 0.0;
	if(iw > 0 && ih > 0)
		ratio = svglenr(ws) / svglenr(hs);	# as written: 496.128 by 132.667 is not 496 by 133
	else if((vb := viewbox(vs)) != nil && vb[2] > 0.0 && vb[3] > 0.0)
		ratio = vb[2] / vb[3];
	return (iw, ih, ratio, svgpct(ws), svgpct(hs));
}

# an SVG length that is a percentage: its value, else 0
svgpct(s: string): real
{
	if(s == nil || len s < 2 || s[len s - 1] != '%')
		return 0.0;
	i := 0;
	while(i < len s - 1 && (s[i] >= '0' && s[i] <= '9' || s[i] == '.' || s[i] == ' '))
		i++;
	if(i == 0)
		return 0.0;
	return real s[0:i];
}

# an SVG length in CSS pixels, -1 for none or a percentage
svglen(s: string): int
{
	v := svglenr(s);
	if(v < 0.0)
		return -1;
	return int v;	# to the nearest
}

# the same, as it is written: -1.0 none
svglenr(s: string): real
{
	if(s == nil)
		return -1.0;
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	st := i;
	while(i < len s && (s[i] >= '0' && s[i] <= '9' || s[i] == '.' || s[i] == '-' || s[i] == '+' || s[i] == 'e' || s[i] == 'E'))
		i++;
	if(i == st)
		return -1.0;
	v := real s[st:i];
	u := s[i:];
	while(len u > 0 && (u[len u-1] == ' ' || u[len u-1] == '\t' || u[len u-1] == '\n' || u[len u-1] == '\r'))
		u = u[0:len u-1];
	case lower(u) {
	"" or "px" =>	;
	"pt" =>	v = v * 96.0 / 72.0;
	"pc" =>	v = v * 16.0;
	"in" =>	v = v * 96.0;
	"cm" =>	v = v * 96.0 / 2.54;
	"mm" =>	v = v * 96.0 / 25.4;
	"em" or "rem" =>	v = v * 16.0;
	* =>	return -1.0;
	}
	if(v < 0.0)
		return -1.0;
	return v;
}

# remove attribute nm="..." from a tag's text; its value
dropattr(tag, nm: string): (string, string)
{
	for(i := 0; (i = strindex(tag, nm, i)) >= 0; i += len nm) {
		if(i > 0 && tag[i-1] != ' ' && tag[i-1] != '\t' && tag[i-1] != '\n' && tag[i-1] != '\r')
			continue;
		j := i + len nm;
		while(j < len tag && (tag[j] == ' ' || tag[j] == '\t'))
			j++;
		if(j >= len tag || tag[j] != '=')
			continue;
		j++;
		while(j < len tag && (tag[j] == ' ' || tag[j] == '\t'))
			j++;
		if(j >= len tag)
			return (tag, nil);
		q := tag[j];
		v0, v1, end: int;
		if(q == '"' || q == '\'') {
			v0 = j + 1;
			for(v1 = v0; v1 < len tag && tag[v1] != q; v1++)
				;
			end = v1 + 1;
		} else {
			v0 = j;
			for(v1 = v0; v1 < len tag && tag[v1] != ' ' && tag[v1] != '>' && tag[v1] != '/'; v1++)
				;
			end = v1;
		}
		if(end > len tag)
			end = len tag;
		return (tag[0:i] + tag[end:], tag[v0:v1]);
	}
	return (tag, nil);
}

strindex(s, t: string, from: int): int
{
	for(i := from; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return i;
	return -1;
}

# The concrete size of a background image (Backgrounds 3 §3.9, Images
# 3 §4.4) from its intrinsic width and height (-1: none), its ratio
# (0: none) and the positioning area: contain and cover keep the ratio
# when there is one, else fill the area; auto takes the intrinsic
# size, one side from the other through the ratio, a ratio alone as
# contain, and nothing as the area's size.
concretesize(bg: ref Style->Bg, iw, ih: int, ratio: real, aw, ah: int): (real, real)
{
	w := real aw;
	h := real ah;
	if(bg.sizex.kind == Style->Lcontent && (bg.sizex.px == -1.0 || bg.sizex.px == -2.0)) {
		if(ratio > 0.0) {
			h = w / ratio;
			if(bg.sizex.px == -2.0 && h > real ah || bg.sizex.px == -1.0 && h < real ah) {
				h = real ah;
				w = h * ratio;
			}
		}
		return (w, h);
	}
	xa := bg.sizex.isauto();
	ya := bg.sizey.isauto();
	if(!xa)
		w = bg.sizex.resolve(real aw);
	if(!ya)
		h = bg.sizey.resolve(real ah);
	if(xa && ya) {
		if(iw >= 0 && ih >= 0)
			(w, h) = (real iw, real ih);
		else if(iw >= 0) {
			w = real iw;
			if(ratio > 0.0)
				h = w / ratio;
		} else if(ih >= 0) {
			h = real ih;
			if(ratio > 0.0)
				w = h * ratio;
		} else if(ratio > 0.0) {
			h = w / ratio;
			if(h > real ah) {
				h = real ah;
				w = h * ratio;
			}
		}
	} else if(!xa && ya) {
		if(ratio > 0.0)
			h = w / ratio;
		else if(ih >= 0)
			h = real ih;
	} else if(xa && !ya) {
		if(ratio > 0.0)
			w = h * ratio;
		else if(iw >= 0)
			w = real iw;
	}
	return (w, h);
}

bgurl(t: ref Css->Tok): string
{
	if(t.kind == Css->Kurl)
		return t.s;
	if(t.kind == Css->Kfunction && t.s == "url")
		for(k := 0; k < len t.kids; k++)
			if(t.kids[k].kind == Css->Kstring)
				return t.kids[k].s;
	return nil;
}

listurl(st: ref St): string
{
	if(st == nil || st.listimage == nil)
		return nil;
	return bgurl(st.listimage);
}

bgurls(st: ref St): list of string
{
	r: list of string;
	for(i := 0; i < len st.bg; i++)
		if(st.bg[i].img != nil && (u := bgurl(st.bg[i].img)) != nil)
			r = u :: r;
	for(i = 0; i < len st.mask; i++)
		if(st.mask[i].img != nil && (mu := bgurl(st.mask[i].img)) != nil)
			r = mu :: r;
	if(st.listimage != nil && (lu := bgurl(st.listimage)) != nil)
		r = lu :: r;
	if(st.bimage != nil && st.bimage.src != nil && (bu := bgurl(st.bimage.src)) != nil)
		r = bu :: r;
	return r;
}

paintbg(dst: ref Image, b: ref Box, r: Rect, bg: ref Style->Bg)
{
	if(turn != 0 && !oncanvas && !bg.attfixed && !bg.attlocal && b.orth == nil) {
		bgturned(dst, b, r, bg);
		return;
	}
	grad := bg.img.kind == Css->Kfunction && bg.img.s != "url";
	img: ref Image;
	u := "";
	if(!grad) {
		u = bgurl(bg.img);
		if(u == nil)
			return;
		img = urlimage(u, b.st);
		if(img == nil)
			return;
	}
	pad := Rect((r.min.x + b.bl, r.min.y + b.bt), (r.max.x - b.br, r.max.y - b.bb));
	cbox := Rect((pad.min.x + b.pl, pad.min.y + b.pt), (pad.max.x - b.pr, pad.max.y - b.pb));
	area := pad;	# background-origin
	case bg.origin {
	Style->BOXborder =>	area = r;
	Style->BOXcontent =>	area = cbox;
	}
	if(bg.attfixed && intransform == 0)
		area = viewport;	# placed against the viewport, still shown only in the box
	else if(bg.attlocal) {
		# placed in the contents as they scroll
		(sp, ok) := localpad(b, r);
		if(ok)
			case bg.origin {
			Style->BOXborder =>	area = Rect((sp.min.x - b.bl, sp.min.y - b.bt), (sp.max.x + b.br, sp.max.y + b.bb));
			Style->BOXcontent =>	area = Rect((sp.min.x + b.pl, sp.min.y + b.pt), (sp.max.x - b.pr, sp.max.y - b.pb));
			* =>	area = sp;
			}
	}
	clip := bgcliprect(b, r, bg.clip, bg.attlocal);	# background-clip
	if(oncanvas)
		clip = viewport;	# the root's background covers the canvas
	aw := area.dx();
	ah := area.dy();
	iw := -1;	# the intrinsic size: a gradient has none
	ih := -1;
	ratio := 0.0;
	svg: array of byte;
	if(!grad) {
		svg = bgsvgof(u);
		if(svg != nil) {
			(iw, ih, ratio, nil, nil) = svgintrinsic(svg);
			if(iw > 0)
				iw = dp(iw);
			if(ih > 0)
				ih = dp(ih);
		} else {
			if(img.r.dx() <= 0 || img.r.dy() <= 0)
				return;
			ratio = real img.r.dx() / real img.r.dy();
			iw = dp(img.r.dx());
			ih = dp(img.r.dy());
		}
	}
	(w, h) := concretesize(bg, iw, ih, ratio, aw, ah);
	# round: as many whole tiles as fit nearest, each scaled to fit
	# exactly; an auto other dimension keeps the ratio (background-size-029)
	if(bg.rx == Style->Rround && w > 0.0) {
		w = real aw / real nearest(real aw / w);
		if(bg.ry != Style->Rround && bg.sizey.isauto() && ratio > 0.0)
			h = w / ratio;
	}
	if(bg.ry == Style->Rround && h > 0.0) {
		h = real ah / real nearest(real ah / h);
		if(bg.rx != Style->Rround && bg.sizex.isauto() && ratio > 0.0)
			w = h * ratio;
	}
	if(svg != nil && bg.rx == Style->Rnorepeat && bg.ry == Style->Rnorepeat && (w > real Bigtile || h > real Bigtile))
		return paintbigsvg(dst, u, svg, bg, w, h, area, clip);
	tw := int w;	# int rounds
	th := int h;
	if(w > 0.0 && tw < 1 && bg.rx != Style->Rnorepeat)	# a sliver still shows when it is repeated into a fill; alone it is nothing (tall--contain--height)
		tw = 1;
	if(h > 0.0 && th < 1 && bg.ry != Style->Rnorepeat)
		th = 1;
	if(tw <= 0 || th <= 0)
		return;
	if(!grad) {
		if(svg != nil)
			img = svgraster(u, svg, tw, th);
		else if(tw != img.r.dx() || th != img.r.dy())
			img = scale(img, tw, th);
		if(img == nil)
			return;
	}
	# background-position: a percentage of the room left over
	px := area.min.x + int bg.posx.resolve(real (aw - tw));	# (min() of percentages of a negative room: background-position-calc-minmax-001)
	py := area.min.y + int bg.posy.resolve(real (ah - th));
	xs := tileplaces(bg.rx, px, tw, area.min.x, aw, clip.min.x, clip.max.x);
	ys := tileplaces(bg.ry, py, th, area.min.y, ah, clip.min.y, clip.max.y);
	oclip := dst.clipr;
	(cr, ok) := oclip.clip(clip);
	if(!ok)
		return;
	dst.clipr = cr;
	if(grad)
		img = gradtile(b, bg, tw, th);	# nil: painted where it falls, a tile at a time
	for(yl := ys; yl != nil; yl = tl yl)
		for(xl := xs; xl != nil; xl = tl xl) {
			x := hd xl;
			y := hd yl;
			tile := Rect((x, y), (x + tw, y + th));
			(t, tok) := tile.clip(cr);
			if(!tok)
				continue;
			if(grad && img == nil)
				paintgradient(dst, b, tile, bg);
			else
				dst.draw(t, img, nil, img.r.min.add(t.min.sub(Point(x, y))));
		}
	dst.clipr = oclip;
}

# An SVG background far larger than any box shows (cover, of a
# viewBox of 2147483647 by 1: its width past an int): drawn at most
# Bigtile a side (both sides scaled alike), and of that the part the
# clip shows, scaled up to where it falls (tall--cover--height)
Bigtile: con 16384;

paintbigsvg(dst: ref Image, u: string, svg: array of byte, bg: ref Style->Bg, w, h: real, area, clip: Rect)
{
	px := real area.min.x + bg.posx.resolve(real area.dx() - w);
	py := real area.min.y + bg.posy.resolve(real area.dy() - h);
	(v, ok) := clip.clip(dst.clipr);
	if(!ok)
		return;
	if(real v.min.x < px)
		v.min.x = int px;
	if(real v.min.y < py)
		v.min.y = int py;
	if(real v.max.x > px + w)
		v.max.x = int (px + w);
	if(real v.max.y > py + h)
		v.max.y = int (py + h);
	if(v.dx() <= 0 || v.dy() <= 0)
		return;
	# scaled down evenly, so that a ratio the SVG keeps is kept
	f := real Bigtile / w;
	if(real Bigtile / h < f)
		f = real Bigtile / h;
	cw := int (w * f);
	ch := int (h * f);
	if(cw < 64 || ch < 64) {
		# a ratio past any picture's (a viewBox of 2147483647 by 1,
		# preserveAspectRatio none): each side held to Bigtile alone
		cw = Bigtile;
		if(w < real cw)
			cw = int w;
		ch = Bigtile;
		if(h < real ch)
			ch = int h;
	}
	if(cw < 1)
		cw = 1;
	if(ch < 1)
		ch = 1;
	small := svgraster(u, svg, cw, ch);
	if(small == nil)
		return;
	sx0 := int ((real v.min.x - px) * real cw / w);
	sx1 := int ((real v.max.x - px) * real cw / w + 0.999);
	sy0 := int ((real v.min.y - py) * real ch / h);
	sy1 := int ((real v.max.y - py) * real ch / h + 0.999);
	if(sx1 <= sx0)
		sx1 = sx0 + 1;
	if(sy1 <= sy0)
		sy1 = sy0 + 1;
	crop := display.newimage(Rect((0, 0), (sx1 - sx0, sy1 - sy0)), small.chans, 0, Draw->Transparent);
	if(crop == nil)
		return;
	crop.draw(crop.r, small, nil, small.r.min.add(Point(sx0, sy0)));
	img := scale(crop, v.dx(), v.dy());
	if(img != nil)
		dst.draw(v, img, nil, img.r.min);
}

# A gradient's tile, drawn once: a gradient is worked out a pixel at a
# time, and was for every tile of every paint.  Tailwind's gutters are
# a repeating gradient in 10px tiles, 8800 of them in a screenful, a
# second a paint; a hero's gradient was worked out again at each step
# of a scroll.  Kept by the layer, the style it was resolved in (its
# lengths and currentcolor) and the size, up to GRADKEEP bytes, the
# least recently used going first; nil for one too large to keep.
GradTile: adt {
	bg:	ref Style->Bg;
	st:	ref St;
	w, h:	int;
	img:	ref Image;
};
gradtiles: list of ref GradTile;
gradbytes := 0;
GRADKEEP: con 32*1024*1024;
GRADONE: con 8*1024*1024;

gradtile(b: ref Box, bg: ref Style->Bg, w, h: int): ref Image
{
	if(4 * w * h > GRADONE)
		return nil;
	keep: list of ref GradTile;
	found: ref GradTile;
	for(l := gradtiles; l != nil; l = tl l) {
		g := hd l;
		if(found == nil && g.bg == bg && g.st == b.st && g.w == w && g.h == h)
			found = g;
		else
			keep = g :: keep;
	}
	if(found != nil) {
		gradtiles = found :: revgt(keep);
		return found.img;
	}
	img := display.newimage(Rect(Point(0, 0), Point(w, h)), Draw->RGBA32, 0, Draw->Transparent);
	if(img == nil)
		return nil;
	paintgradient(img, b, img.r, bg);
	gradbytes += 4 * w * h;
	keep = nil;
	n := 0;
	for(l = gradtiles; l != nil; l = tl l) {
		if(n + 4 * w * h + 4 * (hd l).w * (hd l).h > GRADKEEP)
			break;
		n += 4 * (hd l).w * (hd l).h;
		keep = hd l :: keep;
	}
	gradbytes = n + 4 * w * h;
	gradtiles = ref GradTile(bg, b.st, w, h, img) :: revgt(keep);
	return img;
}

revgt(l: list of ref GradTile): list of ref GradTile
{
	r: list of ref GradTile;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# where the tiles of size t go along one axis, the first at p by
# background-position: repeated and round fill the clip from there;
# space fits whole tiles in the positioning area [a0, a0+aw) with the
# room left shared between them, the first and last touching its
# edges, or one alone at p (Backgrounds 3 §3.4; background-repeat-space-10)
tileplaces(rep, p, t, a0, aw, c0, c1: int): list of int
{
	l: list of int;
	case rep {
	Style->Rnorepeat =>
		return p :: nil;
	Style->Rspace =>
		n := aw / t;
		if(n < 2)
			return p :: nil;
		# the same spacing goes on past the positioning area, into
		# the rest of the painting area (gradient-repeat-spaced-with-borders)
		step := real (aw - t) / real (n - 1);
		i := 0;
		while(a0 + ir(real i * step) > c0)
			i--;
		for(; a0 + ir(real i * step) < c1; i++)
			l = a0 + ir(real i * step) :: l;
		r: list of int;
		for(; l != nil; l = tl l)
			r = hd l :: r;
		return r;
	}
	x0 := p;
	while(x0 > c0)
		x0 -= t;
	for(x := x0; x < c1; x += t)
		l = x :: l;
	r: list of int;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

nearest(x: real): int
{
	n := int x;	# int rounds
	if(n < 1)
		n = 1;
	return n;
}

UNSET: con -1e30;	# a colour stop with no position (yet)

# linear-gradient() and radial-gradient() backgrounds, a pixel at a time
paintgradient(dst: ref Image, b: ref Box, r: Rect, bg: ref Style->Bg)
{
	t := bg.img;
	if(t.kind != Css->Kfunction)
		return;
	kind := -1;
	case t.s {
	"linear-gradient" or "-webkit-linear-gradient" or "repeating-linear-gradient" =>
		kind = Glinear;
	"radial-gradient" or "repeating-radial-gradient" =>
		kind = Gradial;
	"conic-gradient" or "repeating-conic-gradient" =>
		kind = Gconic;
	* =>
		return;
	}
	repeating := t.s == "repeating-linear-gradient" || t.s == "repeating-radial-gradient" || t.s == "repeating-conic-gradient";
	args := commas(t.kids);
	if(args == nil)
		return;
	g := ref Grad(nil, nil, nil, Style->CSsrgb, Style->Hshorter);
	fs := b.st.fontsize;
	# the first argument, if it is not a colour stop: the direction,
	# shape or centre, and the colour space ("in oklab")
	a := nows(hd args);
	first := 0;
	if(len a > 0) {
		(isstop, nil) := style->color(a[0:1]);
		first = !isstop;
	}
	ispace := 0;
	if(first) {
		ok: int;
		(ok, a, ispace) = interpspace(a, g);
		if(!ok)
			return;
		args = tl args;
	} else
		a = nil;
	angle := 180.0;	# to bottom
	(gcx, gcy, grx, gry) := (0.0, 0.0, 0.0, 0.0);
	case kind {
	Glinear =>
		# -webkit-linear-gradient is the syntax before the standard's:
		# its angles start east and go anticlockwise, and a side or
		# corner is where the gradient starts, not where it goes (Vue's
		# heading's 315deg ran from blue to green, the wrong way)
		legacy := t.s == "-webkit-linear-gradient";
		if(legacy && len a > 0 && a[0].kind == Css->Kident && lower(a[0].s) != "to") {
			na := array[len a + 1] of ref Css->Tok;
			na[0] = ref Css->Tok(Css->Kident, "to", 0.0, 0, nil);
			for(k := 0; k < len a; k++) {
				na[k+1] = a[k];
				if(a[k].kind == Css->Kident)
					case lower(a[k].s) {
					"left" => na[k+1] = ref Css->Tok(Css->Kident, "right", 0.0, 0, nil);
					"right" => na[k+1] = ref Css->Tok(Css->Kident, "left", 0.0, 0, nil);
					"top" => na[k+1] = ref Css->Tok(Css->Kident, "bottom", 0.0, 0, nil);
					"bottom" => na[k+1] = ref Css->Tok(Css->Kident, "top", 0.0, 0, nil);
					}
			}
			a = na;
		}
		if(len a == 1 && (a[0].kind == Css->Kdimension || a[0].kind == Css->Knumber && a[0].n == 0.0)) {
			(ok, v) := angleof(a[0]);
			if(!ok)
				return;
			angle = v;
			if(legacy)
				angle = 90.0 - v;
		} else if(len a > 1 && a[0].kind == Css->Kident && lower(a[0].s) == "to") {
			# to a side, or a corner: then the line is at right angles
			# to the one through the other two corners (Images 3 §3.1.1)
			(sx, sy) := (0, 0);
			for(k := 1; k < len a; k++) {
				if(a[k].kind != Css->Kident)
					return;
				case lower(a[k].s) {
				"left" => sx = -1;
				"right" => sx = 1;
				"top" => sy = -1;
				"bottom" => sy = 1;
				* => return;
				}
			}
			if(sx == 0 && sy == 0)
				return;
			# the direction (sx·h, sy·w), as an angle clockwise from up
			angle = math->atan2(real (sx * nz1(r.dy())), -real (sy * nz1(r.dx()))) * 180.0 / Math->Pi;
			if(sy == 0)
				angle = real (90 * sx);
			else if(sx == 0)
				angle = real (90 + 90 * sy);
		} else if(len a > 0)
			return;
	Gradial =>
		ok := 1;
		(ok, gcx, gcy, grx, gry) = radialshape(a, r, fs);
		if(!ok)
			return;
	Gconic =>
		# [from <angle>] [at <position>]
		gcx = real (r.min.x + r.max.x) / 2.0;
		gcy = real (r.min.y + r.max.y) / 2.0;
		angle = 0.0;
		k := 0;
		if(k < len a && a[k].kind == Css->Kident && lower(a[k].s) == "from") {
			if(k+1 >= len a)
				return;
			(ok, v) := angleof(a[k+1]);
			if(!ok)
				return;
			angle = v;
			k += 2;
		}
		if(k < len a) {
			if(a[k].kind != Css->Kident || lower(a[k].s) != "at")
				return;
			(ok, x, y) := gradpos(a[k+1:], real r.dx(), real r.dy(), fs);
			if(!ok)
				return;
			(gcx, gcy) = (real r.min.x + x, real r.min.y + y);
		}
	}
	# the gradient line's length, for stops given as lengths
	rad := angle * Math->Pi / 180.0;
	dx := math->sin(rad);
	dy := -math->cos(rad);
	linelen := math->fabs(real r.dx()*dx) + math->fabs(real r.dy()*dy);
	if(kind == Gradial)
		linelen = grx;
	gradcur = b.st.color;
	if(!stops(g, args, kind, linelen, fs, ispace))
		return;
	oclip := dst.clipr;
	(cr, ok) := oclip.clip(r);
	if(!ok)
		return;
	# each pixel its colour, from how far along the gradient line it
	# is, out along the ray, or round from the start angle
	case kind {
	Glinear =>
		cx := real (r.min.x + r.max.x) / 2.0;
		cy := real (r.min.y + r.max.y) / 2.0;
		gradpixels(dst, cr, kind, repeating, cx, cy, dx, dy, linelen, g);
	Gradial =>
		gradpixels(dst, cr, kind, repeating, gcx, gcy, grx, gry, 0.0, g);
	Gconic =>
		gradpixels(dst, cr, kind, repeating, gcx, gcy, rad, 0.0, 0.0, g);
	}
}

Glinear, Gradial, Gconic: con iota;

# a gradient's colour stops, where they are (0 to 1 along the line), the
# hints between them, and how colours mix
Grad: adt {
	cols:	array of int;
	pos:	array of real;
	hints:	array of real;	# hints[i], before stop i: where the midway colour falls; UNSET none
	space:	int;
	hue:	int;
};


# "in <space> [<hue method> hue]" out of a gradient's first argument:
# (ok, what is left, whether it was there)
interpspace(a: array of ref Css->Tok, g: ref Grad): (int, array of ref Css->Tok, int)
{
	for(i := 0; i < len a; i++) {
		if(a[i].kind != Css->Kident || lower(a[i].s) != "in")
			continue;
		if(i+1 >= len a || a[i+1].kind != Css->Kident)
			return (0, nil, 0);
		j := i+2;
		g.space = style->mixspace(lower(a[i+1].s));
		if(g.space < 0)
			return (0, nil, 0);
		if(j+1 < len a && a[j].kind == Css->Kident && a[j+1].kind == Css->Kident && lower(a[j+1].s) == "hue") {
			g.hue = style->huemethod(lower(a[j].s));
			if(!style->polar(g.space) || g.hue < 0)
				return (0, nil, 0);
			j += 2;
		}
		r := array[len a - (j - i)] of ref Css->Tok;
		r[0:] = a[0:i];
		r[i:] = a[j:];
		return (1, r, 1);
	}
	return (1, a, 0);
}

# an angle token in degrees
angleof(t: ref Css->Tok): (int, real)
{
	if(t.kind == Css->Knumber && t.n == 0.0)
		return (1, 0.0);
	if(t.kind != Css->Kdimension)
		return (0, 0.0);
	case t.s {
	"deg" => return (1, t.n);
	"turn" => return (1, t.n * 360.0);
	"rad" => return (1, t.n * 180.0 / Math->Pi);
	"grad" => return (1, t.n * 0.9);
	}
	return (0, 0.0);
}

# A gradient's colour stops and hints, into g, their places made
# definite (Images 3 §3.5.3); 0 if they are not right.  A conic
# gradient's are angles; the others' lengths along the line l long.
gradcur := 0;	# what currentcolor is in the gradient being worked out: its box's colour

stops(g: ref Grad, args: list of array of ref Css->Tok, kind: int, l, fs: real, ispace: int): int
{
	n := len args;
	if(n < 1)
		return 0;
	cols := array[2*n] of int;
	pos := array[2*n] of real;
	hints := array[2*n] of {* => UNSET};
	k := 0;
	modern := 0;
	for(; args != nil; args = tl args) {
		a := nows(hd args);
		if(len a == 0)
			return 0;
		(ok, c) := style->colorin(a[0:1], gradcur);
		if(ok && c == Style->Ccurrent)
			c = gradcur;	# (background-image-gradient-currentcolor-linear-repaint, -self-repaint)
		if(!ok) {
			# a hint: a place alone, between two stops
			if(len a != 1 || k == 0 || tl args == nil || hints[k] != UNSET)
				return 0;
			(hok, h) := stoppos(a[0], kind, l, fs);
			if(!hok)
				return 0;
			hints[k] = h;
			continue;
		}
		if(a[0].kind == Css->Kfunction)
			case lower(a[0].s) {
			"oklab" or "oklch" or "lab" or "lch" or "color" or "hwb" =>
				modern = 1;
			}
		# a colour with two places is two stops (Images 4 §3.4.1)
		if(len a > 3)
			return 0;
		for(j := 1; j < len a; j++) {
			(pok, p) := stoppos(a[j], kind, l, fs);
			if(!pok)
				return 0;
			cols[k] = c;
			pos[k++] = p;
		}
		if(len a == 1) {
			cols[k] = c;
			pos[k++] = UNSET;
		}
	}
	if(k == 0)
		return 0;
	if(!ispace && modern)
		g.space = Style->CSoklab;	# a CSS Color 4 colour among them: they mix in oklab (Color 4 §12.1)
	cols = cols[0:k];
	pos = pos[0:k];
	hints = hints[0:k];
	if(pos[0] == UNSET)
		pos[0] = 0.0;
	if(pos[k-1] == UNSET)
		pos[k-1] = 1.0;
	most := pos[0];
	for(q := 1; q < k; q++)
		if(pos[q] != UNSET) {
			if(pos[q] < most)
				pos[q] = most;	# a stop before one before it is at that one
			most = pos[q];
		}
	for(i := 1; i < k-1; i++)
		if(pos[i] == UNSET) {
			j := i;
			while(pos[j] == UNSET)
				j++;
			for(m := i; m < j; m++)
				pos[m] = pos[i-1] + (pos[j] - pos[i-1]) * real (m - i + 1) / real (j - i + 1);
		}
	g.cols = cols;
	g.pos = pos;
	g.hints = hints;
	return 1;
}

# a colour stop's place: along the line, as a fraction of it; round, as one of a turn
stoppos(t: ref Css->Tok, kind: int, l, fs: real): (int, real)
{
	if(kind == Gconic) {
		if(t.kind == Css->Kpercent)
			return (1, t.n / 100.0);
		(ok, v) := angleof(t);
		if(ok)
			return (1, v / 360.0);
		if(t.kind == Css->Kfunction && t.s == "calc") {
			# a calc of a percentage, say
			(ok, v) = tokpx(t, 1.0, fs);
			return (ok, v);
		}
		return (0, 0.0);
	}
	if(l <= 0.0) {
		if(t.kind == Css->Kpercent)
			return (1, t.n / 100.0);
		(ok, v) := tokpx(t, 0.0, fs);
		if(!ok)
			return (0, 0.0);
		if(v > 0.0)
			return (1, 1e9);
		if(v < 0.0)
			return (1, -1e9);
		return (1, 0.0);
	}
	(ok, v) := tokpx(t, l, fs);
	if(!ok)
		return (0, 0.0);
	if(v > -1e7 && v < 1e7)
		v = math->floor(v * 64.0 + 0.5) / 64.0;	# a length as Blink keeps one, in 64ths of a pixel: calc(10% + 20px) is 30px as 30px is (calc-background-linear-gradient-1)
	return (1, v / l);
}

# A gradient over cr, a pixel at a time, through a table of the stops'
# colours, premultiplied.  Linear: (cx, cy) the box's centre, (ax, ay)
# the line's direction, l its length.  Radial: (cx, cy) the centre, ax
# and ay the radii.  Conic: (cx, cy) the centre, ax the start angle in
# radians.  t is where a pixel's centre falls: 0 at the first stop's
# place, 1 at the line's end, on the ending shape, or a turn round.
gradpixels(dst: ref Image, cr: Rect, kind, repeating: int, cx, cy, ax, ay, l: real, g: ref Grad)
{
	w := cr.dx();
	h := cr.dy();
	if(w <= 0 || h <= 0)
		return;
	img := display.newimage(cr, Draw->RGBA32, 0, Draw->Transparent);
	if(img == nil)
		return;
	pos := g.pos;
	np := len pos;
	# the table spans the stops, and the whole line, ray or turn
	(tlo, thi) := (0.0, 1.0);
	if(repeating)
		(tlo, thi) = (pos[0], pos[np-1]);
	else {
		if(pos[0] < tlo)
			tlo = pos[0];
		if(pos[np-1] > thi)
			thi = pos[np-1];
		if(tlo < -4.0)
			tlo = -4.0;	# (a stop far off: the colours near enough are what is seen)
		if(thi > 5.0)
			thi = 5.0;
	}
	span := thi - tlo;
	buf := array[w*h*4] of byte;
	if(span <= 0.0 || kind == Gradial && (ax <= 0.0 || ay <= 0.0) || kind == Glinear && l <= 0.0) {
		# nothing to spread over: the average colour, or the last
		c := g.cols[np-1];
		if(repeating)
			c = gradcolor(g, (pos[0] + pos[np-1]) / 2.0);
		px := premul(c);
		for(q := 0; q < len buf; q += 4)
			buf[q:] = px;
		img.writepixels(cr, buf);
		dst.draw(cr, img, nil, cr.min);
		return;
	}
	N := 1024;
	if(span > 1.0)
		N = int (1024.0 * span);
	if(N > 8192)
		N = 8192;
	lut := array[4*(N+1)] of byte;
	for(i := 0; i <= N; i++)
		lut[4*i:] = premul(gradcolor(g, tlo + span * real i / real N));
	f := real N / span;	# table entries per unit of t
	k := 0;
	TWOPI := 2.0 * Math->Pi;
	for(y := 0; y < h; y++) {
		py := real (cr.min.y + y) + 0.5 - cy;
		for(x := 0; x < w; x++) {
			px := real (cr.min.x + x) + 0.5 - cx;
			t: real;
			case kind {
			Glinear =>
				t = (px*ax + py*ay) / l + 0.5;
			Gradial =>
				ux := px / ax;
				uy := py / ay;
				t = math->sqrt(ux*ux + uy*uy);
			* =>
				a := math->atan2(px, -py) - ax;	# clockwise from up, less the start
				a = math->fmod(a, TWOPI);
				if(a < 0.0)
					a += TWOPI;
				t = a / TWOPI;
			}
			t = (t - tlo) * f;
			if(repeating) {
				t = math->fmod(t, real N);
				if(t < 0.0)
					t += real N;
			}
			j := 0;
			if(t >= real N)
				j = N;
			else if(t > 0.0)
				j = int t;	# (rounds)
			j *= 4;
			buf[k] = lut[j];
			buf[k+1] = lut[j+1];
			buf[k+2] = lut[j+2];
			buf[k+3] = lut[j+3];
			k += 4;
		}
	}
	img.writepixels(cr, buf);
	dst.draw(cr, img, nil, cr.min);
}

# a colour as a premultiplied RGBA32 pixel's bytes: alpha, blue, green, red
premul(c: int): array of byte
{
	a := c & 255;
	return array[] of {byte a, byte ((((c >> 8) & 255) * a + 127) / 255), byte ((((c >> 16) & 255) * a + 127) / 255), byte ((((c >> 24) & 255) * a + 127) / 255)};
}

# A radial gradient's ending shape over r, from its first argument a
# (nil: the default, an ellipse to the farthest corner, centred):
# (ok, centre x, y, radius x, y) (Images 3 §3.2.1)
radialshape(a: array of ref Css->Tok, r: Rect, fs: real): (int, real, real, real, real)
{
	w := real r.dx();
	h := real r.dy();
	circle := -1;	# not said
	size := "farthest-corner";
	lens: list of ref Css->Tok;
	i := 0;
	shape:
	for(; i < len a; i++) {
		t := a[i];
		if(t.kind == Css->Kident) {
			case lower(t.s) {
			"circle" => circle = 1;
			"ellipse" => circle = 0;
			"closest-side" or "farthest-side" or "closest-corner" or "farthest-corner" => size = lower(t.s);
			"at" => break shape;
			* => return (0, 0.0, 0.0, 0.0, 0.0);
			}
		} else
			lens = t :: lens;
	}
	# at <position>: as background-position, centre by default
	(cx, cy) := (w/2.0, h/2.0);
	if(i < len a) {
		ok: int;
		(ok, cx, cy) = gradpos(a[i+1:], w, h, fs);
		if(!ok)
			return (0, 0.0, 0.0, 0.0, 0.0);
	}
	(rx, ry) := (0.0, 0.0);
	nl := len lens;
	if(nl > 0) {
		if(nl > 2 || nl == 1 && circle == 0 || nl == 2 && circle == 1)
			return (0, 0.0, 0.0, 0.0, 0.0);
		if(nl == 1) {
			(ok, v) := tokpx(hd lens, w, fs);
			if(!ok || (hd lens).kind == Css->Kpercent)
				return (0, 0.0, 0.0, 0.0, 0.0);	# a circle's size is a length
			(rx, ry) = (v, v);
		} else {
			(ok1, vy) := tokpx(hd lens, h, fs);	# (lens is reversed)
			(ok2, vx) := tokpx(hd tl lens, w, fs);
			if(!ok1 || !ok2)
				return (0, 0.0, 0.0, 0.0, 0.0);
			(rx, ry) = (vx, vy);
		}
		if(rx < 0.0 || ry < 0.0)
			return (0, 0.0, 0.0, 0.0, 0.0);
	} else {
		(sx, sy) := (minf(cx, w - cx), minf(cy, h - cy));	# closest side, each way
		if(size == "farthest-side" || size == "farthest-corner")
			(sx, sy) = (maxf(math->fabs(cx), math->fabs(w - cx)), maxf(math->fabs(cy), math->fabs(h - cy)));
		if(sx < 0.0)
			sx = 0.0;
		if(sy < 0.0)
			sy = 0.0;
		corner := size == "closest-corner" || size == "farthest-corner";
		if(circle == 1) {
			if(corner)
				rx = math->sqrt(sx*sx + sy*sy);
			else if(size == "closest-side")
				rx = minf(sx, sy);
			else
				rx = maxf(sx, sy);
			ry = rx;
		} else if(corner)
			(rx, ry) = (sx * math->sqrt(2.0), sy * math->sqrt(2.0));	# the side's shape, through the corner
		else
			(rx, ry) = (sx, sy);
	}
	return (1, real r.min.x + cx, real r.min.y + cy, rx, ry);
}

# a gradient's <position> in a w×h box: (ok, x, y)
gradpos(a: array of ref Css->Tok, w, h, fs: real): (int, real, real)
{
	if(len a == 0 || len a > 4)
		return (0, 0.0, 0.0);
	x := w/2.0;
	y := h/2.0;
	# keywords say which axis; a length or percentage takes the next free one
	xset := 0;
	yset := 0;
	for(i := 0; i < len a; i++) {
		t := a[i];
		if(t.kind == Css->Kident) {
			kw := lower(t.s);
			off := 0.0;
			if(i+1 < len a && a[i+1].kind != Css->Kident && len a > 2) {
				# "right 10px": an offset from that edge
				ok: int;
				basis := w;
				if(kw == "top" || kw == "bottom")
					basis = h;
				(ok, off) = tokpx(a[i+1], basis, fs);
				if(!ok)
					return (0, 0.0, 0.0);
				i++;
			}
			case kw {
			"left" => (x, xset) = (off, 1);
			"right" => (x, xset) = (w - off, 1);
			"top" => (y, yset) = (off, 1);
			"bottom" => (y, yset) = (h - off, 1);
			"center" =>
				if(!xset && i == 0 && !(len a > 1 && a[1].kind == Css->Kident && (lower(a[1].s) == "left" || lower(a[1].s) == "right")))
					xset = 1;
				else
					yset = 1;
			* => return (0, 0.0, 0.0);
			}
		} else if(!xset) {
			(ok, v) := tokpx(t, w, fs);
			if(!ok)
				return (0, 0.0, 0.0);
			(x, xset) = (v, 1);
		} else {
			(ok, v) := tokpx(t, h, fs);
			if(!ok)
				return (0, 0.0, 0.0);
			(y, yset) = (v, 1);
		}
	}
	return (1, x, y);
}

# a length or percentage token in px: percentages of basis
tokpx(t: ref Css->Tok, basis, fs: real): (int, real)
{
	case t.kind {
	Css->Kpercent =>
		return (1, t.n * basis / 100.0);
	Css->Knumber =>
		if(t.n == 0.0)
			return (1, 0.0);
	Css->Kdimension =>
		case t.s {
		"px" => return (1, t.n);
		"em" => return (1, t.n * fs);
		"rem" => return (1, t.n * 16.0);
		"pt" => return (1, t.n * 4.0 / 3.0);
		}
	Css->Kfunction =>
		if(t.s == "calc") {
			c := ref Calc(nows(t.kids), 0, basis, fs, 1);
			v := calcsum(c);
			if(c.ok && c.i == len c.t)
				return (1, v);
		}
	}
	return (0, 0.0);
}

INF: con 1e30;	# calc()'s infinity, near enough

# a calc() of lengths and percentages being worked out, in px
Calc: adt {
	t:	array of ref Css->Tok;
	i:	int;
	basis, fs:	real;
	ok:	int;
};

calcsum(c: ref Calc): real
{
	v := calcprod(c);
	while(c.ok && c.i < len c.t && c.t[c.i].kind == Css->Kdelim && (c.t[c.i].s == "+" || c.t[c.i].s == "-")) {
		op := c.t[c.i++].s;
		w := calcprod(c);
		if(op == "+")
			v += w;
		else
			v -= w;
	}
	return v;
}

calcprod(c: ref Calc): real
{
	v := calcterm(c);
	while(c.ok && c.i < len c.t && c.t[c.i].kind == Css->Kdelim && (c.t[c.i].s == "*" || c.t[c.i].s == "/")) {
		op := c.t[c.i++].s;
		w := calcterm(c);
		if(op == "*")
			v *= w;
		else if(w != 0.0)
			v /= w;
		else if(v > 0.0)
			v = INF;	# x/0 is infinite (Values 4 §10.9)
		else if(v < 0.0)
			v = -INF;
	}
	return v;
}

calcterm(c: ref Calc): real
{
	if(c.i >= len c.t) {
		c.ok = 0;
		return 0.0;
	}
	t := c.t[c.i++];
	case t.kind {
	Css->Knumber =>
		return t.n;
	Css->Kident =>
		case lower(t.s) {
		"infinity" => return INF;
		"-infinity" => return -INF;
		"pi" => return Math->Pi;
		"e" => return 2.718281828459045;
		}
	Css->Kblock =>
		if(t.s == "(") {
			d := ref Calc(nows(t.kids), 0, c.basis, c.fs, 1);
			v := calcsum(d);
			if(!d.ok || d.i != len d.t)
				c.ok = 0;
			return v;
		}
	* =>
		(ok, v) := tokpx(t, c.basis, c.fs);
		if(ok)
			return v;
	}
	c.ok = 0;
	return 0.0;
}

# one band of a gradient: c, or with a mask c opaque and its alpha into
# the mask as a grey
gradband(dst, mask: ref Image, p: ref Path, c: int)
{
	if(mask == nil) {
		dst.fillpath(p, ~0, colorimg(c), (0, 0));
		return;
	}
	a := c & 255;
	dst.fillpath(p, ~0, colorimg(c | 255), (0, 0));
	mask.fillpath(p, ~0, colorimg(a << 24 | a << 16 | a << 8 | 255), (0, 0));
}

# the colour at t along a gradient: between the stops either side,
# bent by a hint between them, mixed in the gradient's colour space
gradcolor(g: ref Grad, t: real): int
{
	cols := g.cols;
	pos := g.pos;
	if(t <= pos[0])
		return cols[0];
	for(i := 1; i < len cols; i++)
		if(t <= pos[i]) {
			span := pos[i] - pos[i-1];
			f := 1.0;
			if(span > 0.0)
				f = (t - pos[i-1]) / span;
			if(g.hints[i] != UNSET) {
				# the hint is where the colours mix half and half (Images 4 §3.5.3)
				h := 0.5;
				if(span > 0.0)
					h = (g.hints[i] - pos[i-1]) / span;
				if(h <= 0.0)
					f = 1.0;
				else if(h >= 1.0)
					f = 0.0;
				else
					f = math->pow(f, math->log(0.5) / math->log(h));
			}
			if(g.space == Style->CSsrgb)
				return pmix(cols[i-1], cols[i], f);
			return style->spacemix(cols[i-1], cols[i], f, g.space, g.hue);
		}
	return cols[len cols - 1];
}

# Gradients interpolate premultiplied (Images 3 §3.4.2): toward
# transparent a colour fades, rather than darkening toward the black
# that transparent is (vale.rocks's magenta header went murky grey).
pmix(a, b: int, f: real): int
{
	aa := real (a & 255);
	ba := real (b & 255);
	al := aa * (1.0 - f) + ba * f;
	if(al <= 0.0)
		return 0;
	r := int al & 255;	# (int rounds)
	for(sh := 24; sh >= 8; sh -= 8) {
		x := (real ((a >> sh) & 255) * aa * (1.0 - f) + real ((b >> sh) & 255) * ba * f) / al;
		if(x > 255.0)
			x = 255.0;
		r |= (int x & 255) << sh;
	}
	return r;
}

mix(a, b: int, f: real): int
{
	r := 0;
	for(sh := 24; sh >= 0; sh -= 8) {
		x := real ((a >> sh) & 255) * (1.0 - f) + real ((b >> sh) & 255) * f;
		r |= (int x & 255) << sh;
	}
	return r;
}

commas(v: array of ref Tok): list of array of ref Tok
{
	r: list of array of ref Tok;
	st := 0;
	for(i := 0; i <= len v; i++)
		if(i == len v || v[i].kind == Css->Kcomma) {
			r = v[st:i] :: r;
			st = i+1;
		}
	o: list of array of ref Tok;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

nows(v: array of ref Tok): array of ref Tok
{
	n := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind != Css->Kws)
			n++;
	r := array[n] of ref Tok;
	n = 0;
	for(i = 0; i < len v; i++)
		if(v[i].kind != Css->Kws)
			r[n++] = v[i];
	return r;
}

# an input of type checkbox or radio
isrange(b: ref Box): int
{
	return b.kind == Kreplaced && b.node != 0 && curdoc != nil && curdoc.nodes[b.node].tag == Dom->Tinput &&
		lower(curdoc.attr(b.node, "type")) == "range";
}

checkable(b: ref Box): int
{
	if(b.node == 0 || curdoc == nil || curdoc.nodes[b.node].tag != Dom->Tinput)
		return 0;
	t := lower(curdoc.attr(b.node, "type"));
	return t == "checkbox" || t == "radio";
}

# A checkbox or radio button as browsers draw one: an outlined square
# (slightly rounded) or circle, and when checked filled with the accent
# colour around a white tick or dot.
paintcheck(dst: ref Image, b: ref Box, r: Rect)
{
	if(r.dx() < 4 || r.dy() < 4)
		return;
	radio := lower(curdoc.attr(b.node, "type")) == "radio";
	on := curdoc.hasattr(b.node, "checked");
	accent := b.st.accent;
	if(accent == 0 || accent == Style->Ccurrent)
		accent = int 16r0075FFFF;
	grey := colorimg(int 16r767676FF);
	white := colorimg(int 16rFFFFFFFF);
	fill := colorimg(accent);
	if(radio) {
		c := Point((r.min.x + r.max.x) / 2, (r.min.y + r.max.y) / 2);
		rad := r.dx();
		if(r.dy() < rad)
			rad = r.dy();
		rad = rad / 2 - 1;
		if(on) {
			dst.fillellipse(c, rad, rad, fill, (0, 0));
			dst.fillellipse(c, rad - 1, rad - 1, white, (0, 0));
			dst.fillellipse(c, rad - 3, rad - 3, fill, (0, 0));
		} else {
			dst.fillellipse(c, rad, rad, white, (0, 0));
			dst.ellipse(c, rad, rad, 0, grey, (0, 0));
		}
		return;
	}
	if(on) {
		dst.draw(r.inset(1), fill, nil, (0, 0));
		dst.draw(Rect((r.min.x + 1, r.min.y), (r.max.x - 1, r.min.y + 1)), fill, nil, (0, 0));
		dst.draw(Rect((r.min.x + 1, r.max.y - 1), (r.max.x - 1, r.max.y)), fill, nil, (0, 0));
		dst.draw(Rect((r.min.x, r.min.y + 1), (r.min.x + 1, r.max.y - 1)), fill, nil, (0, 0));
		dst.draw(Rect((r.max.x - 1, r.min.y + 1), (r.max.x, r.max.y - 1)), fill, nil, (0, 0));
		# the tick
		w := r.dx();
		h := r.dy();
		p0 := Point(r.min.x + w * 22 / 100, r.min.y + h * 52 / 100);
		p1 := Point(r.min.x + w * 42 / 100, r.min.y + h * 72 / 100);
		p2 := Point(r.min.x + w * 78 / 100, r.min.y + h * 30 / 100);
		dst.line(p0, p1, Draw->Endsquare, Draw->Endsquare, 1, white, (0, 0));
		dst.line(p1, p2, Draw->Endsquare, Draw->Endsquare, 1, white, (0, 0));
	} else {
		dst.draw(r.inset(1), white, nil, (0, 0));
		dst.border(r, 1, grey, (0, 0));
	}
}

paintreplaced(dst: ref Image, b: ref Box, r: Rect)
{
	if(b.orth != nil) {
		orthpaint(dst, b, r, dst.clipr, nil);
		return;
	}
	if(textmask)
		return;
	cr := Rect((r.min.x + b.bl + b.pl, r.min.y + b.bt + b.pt), (r.max.x - b.br - b.pr, r.max.y - b.bb - b.pb));
	if(b.img != nil) {
		img := b.img;
		# object-fit: the image's size in the content box, centred
		# there and cut off at its edges (Images 3 §5.5)
		(dw, dh) := objectbox(b);
		dr := Rect((cr.min.x + int b.st.objx.resolve(real (cr.dx() - dw)),
			cr.min.y + int b.st.objy.resolve(real (cr.dy() - dh))), (0, 0));
		dr.max = dr.min.add(Point(dw, dh));
		(sx, sy) := svgext(b);
		if(turn == 0 && (sx != 0 || sy != 0) && img.r.dx() == dw + 2*sx && img.r.dy() == dh + 2*sy) {
			# an svg drawn past its box: there, unclipped by its corners
			dr = Rect((dr.min.x - sx, dr.min.y - sy), (dr.max.x + sx, dr.max.y + sy));
			cr = Rect((cr.min.x - sx, cr.min.y - sy), (cr.max.x + sx, cr.max.y + sy));
			(vis, ok) := cr.clip(dr);
			if(ok && rectok(vis))
				dst.draw(vis, img, nil, img.r.min.add(vis.min.sub(dr.min)));
			return;
		}
		if(turn != 0) {
			# upright once the boxes it is in are turned
			(pw, ph) := (dw, dh);
			if(turn & 1)
				(pw, ph) = (dh, dw);
			if(img.r.dx() != pw || img.r.dy() != ph)
				img = scale(img, pw, ph);
			img = rotimg(img, 4 - turn);
		} else if(img.r.dx() != dw || img.r.dy() != dh)
			img = scale(img, dw, dh);
		if(img == nil)
			return;
		(vis, ok) := cr.clip(dr);
		if(!ok || !rectok(vis))
			return;
		sp := img.r.min.add(vis.min.sub(dr.min));
		if(hasradius(b)) {
			# clipped to the content box's curve: the corners' radii
			# less the border and padding (Backgrounds 3 §5.3)
			(rtl, rtr, rbr, rbl) := radii(b);
			path := rrect(cr, innerradius(rtl, b.bl + b.pl, b.bt + b.pt), innerradius(rtr, b.br + b.pr, b.bt + b.pt),
				innerradius(rbr, b.br + b.pr, b.bb + b.pb), innerradius(rbl, b.bl + b.pl, b.bb + b.pb));
			roundeddraw(dst, vis, img, sp, path);
		} else
			dst.draw(vis, img, nil, sp);
		return;
	}
	if(b.url != nil && b.hint == 1 && rectok(cr)) {
		# an image left to be clicked for: framed, so it can be found
		c := colorimg(int 16r9E9E9EFF);
		dst.border(cr, 1, c, cr.min);
	}
	if(checkable(b)) {
		paintcheck(dst, b, cr);
		return;
	}
	if(b.text != nil) {
		# alt text, or a form control's value, label or placeholder:
		# one line, centred in the box, cut off at its edge
		f := face(b.st);
		c := b.st.color;
		if(b.hint == 1)
			c = int 16r757575FF;	# a placeholder, as browsers show one
		else if(b.hint)
			c = b.hint;	# as ::placeholder colours it
		y := cr.min.y + (cr.dy() - ir(f.ascent + f.descent)) / 2 + ir(f.ascent);
		oc := dst.clipr;
		(cl, ok) := cr.clip(oc);
		if(ok) {
			dst.clipr = cl;
			x := cr.min.x;
			if(b.url != nil && b.hint == 1)
				x += 4;	# inside its frame
			f.draw(dst, Point(x, y), b.text, colorimg(c), 0);
			dst.clipr = oc;
		}
	}
}

# How far past its content box, each side, an inline <svg> is drawn:
# what overflows it is painted where its overflow is visible, and to
# overflow-clip-margin where it clips (Overflow 3 §3.1, 4 §3.4: a
# replaced element's hidden clips as clip does, overflow-clip-margin-svg).
# Only an svg whose user units are pixels (no viewBox, no size of its own
# that makes one), so the canvas grows by moving its edges.
Svgvisible: con 512;

svgext(b: ref Box): (int, int)
{
	if(!b.svg || b.url != nil || b.node <= 0 || curdoc == nil || b.node >= curdoc.n)
		return (0, 0);
	nd := curdoc.nodes[b.node];
	if(nd == nil || nd.ns != Dom->SVG || nd.name != "svg")
		return (0, 0);
	for(a := nd.attrs; a != nil; a = tl a)
		case (hd a).t0 {
		"viewBox" or "width" or "height" =>
			return (0, 0);
		}
	st := b.st;
	paintc := st.contain & Style->CTpaint;
	cw := b.w - b.bl - b.br - b.pl - b.pr;
	ch := b.h - b.bt - b.bb - b.pt - b.pb;
	e := cw;
	if(ch > e)
		e = ch;
	if(e > Svgvisible)
		e = Svgvisible;
	(ex, ey) := (st.clipmargin, st.clipmargin);
	if(st.overflowx == Style->Ovisible && !paintc)
		ex = e;
	if(st.overflowy == Style->Ovisible && !paintc)
		ey = e;
	if(ex < 0)
		ex = 0;
	if(ey < 0)
		ey = 0;
	return (ex, ey);
}

objectbox(b: ref Box): (int, int)
{
	cw := b.w - b.bl - b.br - b.pl - b.pr;
	ch := b.h - b.bt - b.bb - b.pt - b.pb;
	if(b.img == nil)
		return (cw, ch);
	# its natural size: an SVG's own, where it has one (it is drawn
	# again at the size it comes out); what it lacks, the box's
	(iw, ih) := (b.img.r.dx(), b.img.r.dy());
	if(!b.svg && b.iw > 0 && b.ih > 0)
		(iw, ih) = (b.iw, b.ih);	# its pixels may be fewer: it is decoded at the size it is shown
	if(b.svg) {
		(iw, ih) = (b.iw, b.ih);
		if(iw <= 0 && ih <= 0 && b.iratio > 0.0) {
			# a ratio only: as big as fits, the box being the default size
			(iw, ih) = (cw, int (real cw / b.iratio));
			if(ih > ch)
				(iw, ih) = (int (real ch * b.iratio), ch);
		} else if(iw <= 0 && ih > 0 && b.iratio > 0.0)
			iw = int (real ih * b.iratio);
		else if(ih <= 0 && iw > 0 && b.iratio > 0.0)
			ih = int (real iw / b.iratio);
		if(iw <= 0)
			iw = cw;
		if(ih <= 0)
			ih = ch;
	}
	if(turn & 1) {
		# drawn turned: fitted as it will stand
		(w, h) := objectsize(b.st.objectfit, iw, ih, ch, cw);
		return (h, w);
	}
	return objectsize(b.st.objectfit, iw, ih, cw, ch);
}

# an image of iw×ih in a cw×ch box, by object-fit: 0 fill, 1 contain,
# 2 cover, 3 none, 4 scale-down
objectsize(fit, iw, ih, cw, ch: int): (int, int)
{
	if(fit == 0 || iw <= 0 || ih <= 0)
		return (cw, ch);
	if(fit == 3 || fit == 4 && iw <= cw && ih <= ch)
		return (iw, ih);
	sx := real cw / real iw;
	sy := real ch / real ih;
	sc := sx;
	if(fit == 2) {
		if(sy > sc)
			sc = sy;
	} else if(sy < sc)
		sc = sy;
	return (nz1(int (real iw * sc)), nz1(int (real ih * sc)));
}

# Nearest-neighbour scaling, for images drawn at other than their
# size.  The last few are kept: a page repaints at every scroll, and
# scaling a photograph each time is most of the cost.
Nscaled: con 24;
scaled: list of (ref Image, int, int, ref Image);

scale(src: ref Image, w, h: int): ref Image
{
	for(l := scaled; l != nil; l = tl l) {
		(s, sw, sh, d) := hd l;
		if(s == src && sw == w && sh == h)
			return d;
	}
	d := scale1(src, w, h);
	if(d != nil) {
		if(len scaled >= Nscaled) {
			r: list of (ref Image, int, int, ref Image);
			n := 0;
			for(l = scaled; l != nil && n < Nscaled - 1; l = tl l)
				r = hd l :: r;
			scaled = nil;
			for(; r != nil; r = tl r)
				scaled = hd r :: scaled;
		}
		scaled = (src, w, h, d) :: scaled;
	}
	return d;
}

noeffects := 0;

seteffects(on: int)
{
	noeffects = !on;
}

unscale(src: ref Image)
{
	r: list of (ref Image, int, int, ref Image);
	for(l := scaled; l != nil; l = tl l)
		if((hd l).t0 != src)
			r = hd l :: r;
	scaled = nil;
	for(; r != nil; r = tl r)
		scaled = hd r :: scaled;
}

scaleimage(src: ref Image, w, h: int): ref Image
{
	return scale1(src, w, h);
}

scale1(src: ref Image, w, h: int): ref Image
{
	if(w <= 0 || h <= 0)
		return nil;
	dst := display.newimage(Rect((0, 0), (w, h)), src.chans, 0, Draw->Transparent);
	if(dst == nil)
		return nil;
	sw := src.r.dx();
	sh := src.r.dy();
	# columns first into a strip, then rows
	strip := display.newimage(Rect((0, 0), (w, sh)), src.chans, 0, Draw->Transparent);
	if(strip == nil)
		return nil;
	for(x := 0; x < w; x++) {
		sx := src.r.min.x + x * sw / w;
		strip.draw(Rect((x, 0), (x+1, sh)), src, nil, (sx, src.r.min.y));
	}
	for(y := 0; y < h; y++) {
		sy := y * sh / h;
		dst.draw(Rect((0, y), (w, y+1)), strip, nil, (0, sy));
	}
	return dst;
}

# An inline box with opacity is a group: what is in it is painted into
# a layer of its own, and that is drawn at its opacity (Color 4 �3.2;
# t32-opacity-offscreen-multiple-boxes-2-c): its background under its
# text is not seen through.  The rest of the lines are painted first.
paintlines(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	groups: list of ref Box;
	for(i := 0; i < len b.lines; i++) {
		ln := b.lines[i];
		for(k := 0; k < len ln.frags; k++)
			if((g := fadeof(ln.frags[k], b)) != nil && !inlist(g, groups))
				groups = g :: groups;
	}
	if(groups == nil) {
		paintlines1(dst, b, o, clip, canvasbg);
		return;
	}
	ofade := fadeonly;
	fadeonly = b;	# (b: those in no group)
	paintlines1(dst, b, o, clip, canvasbg);
	for(gl := rev(groups); gl != nil; gl = tl gl) {
		g := hd gl;
		if(g.st.opacity <= 0.0)
			continue;
		r := Rect((NOCLIP, NOCLIP), (-NOCLIP, -NOCLIP));
		for(i = 0; i < len b.lines; i++) {
			ln := b.lines[i];
			for(k := 0; k < len ln.frags; k++) {
				f := ln.frags[k];
				if(fadeof(f, b) != g)
					continue;
				m := max(ln.h, 64);	# (the ink and an inline's background stand out of a line, of no height with line-height: 0)
				fr := Rect((o.x + f.x - m, o.y + ln.y - m), (o.x + f.x + f.w + m, o.y + ln.y + ln.h + m));
				if(f.kind == Fatomic)
					fr = Rect((o.x + f.box.x - m, o.y + f.box.y - m), (o.x + f.box.x + f.box.w + m, o.y + f.box.y + f.box.h + m));
				r = Rect((min(r.min.x, fr.min.x), min(r.min.y, fr.min.y)), (max(r.max.x, fr.max.x), max(r.max.y, fr.max.y)));
			}
		}
		(lr, ok) := r.clip(intersect(clip, dst.clipr));
		if(!ok || !rectok(lr))
			continue;
		img := display.newimage(lr, Draw->RGBA32, 0, Draw->Transparent);
		if(img == nil)
			continue;
		fadeonly = g;
		paintlines1(img, b, o, lr, canvasbg);
		a := int (g.st.opacity * 255.0);
		mask := display.newimage(Rect((0, 0), (1, 1)), Draw->GREY8, 1, (a << 24) | (a << 16) | (a << 8) | 255);
		if(mask != nil)
			dst.draw(lr, img, mask, lr.min);
	}
	fadeonly = ofade;
}

fadeonly: ref Box;	# painting lines: only what is in this group (the block itself: what is in none); nil, all

# the outermost inline with opacity that f is in, below b
fadeof(f: ref Frag, b: ref Box): ref Box
{
	r: ref Box;
	for(p := f.box; p != nil && p != b; p = p.parent)
		if(p.kind == Kinline && p.st.opacity < 1.0)
			r = p;
	return r;
}

inlist(x: ref Box, l: list of ref Box): int
{
	for(; l != nil; l = tl l)
		if(hd l == x)
			return 1;
	return 0;
}

# whether a frag of b's lines is painted in this pass
fadeok(f: ref Frag, b: ref Box): int
{
	if(fadeonly == nil)
		return 1;
	g := fadeof(f, b);
	if(fadeonly == b)
		return g == nil;
	return g == fadeonly;
}

paintlines1(dst: ref Image, b: ref Box, o: Point, clip: Rect, canvasbg: ref Box)
{
	for(i := 0; i < len b.lines; i++) {
		ln := b.lines[i];
		if(o.y + ln.y > clip.max.y && posonly == nil)
			break;
		if(o.y + ln.y + ln.h < clip.min.y && !hasatomic(ln) && posonly == nil)
			continue;	# (a positioned inline box's fragments may be moved off their line: a sticky one)
		if(ln.fl != nil && !textmask && posonly == nil && (visible(ln.fl.bgcolor) || ln.fl.bg != nil))
			paintflbg(dst, b, ln, o);
		# in tree order (CSS 2.2 Appendix E 7.2.1.4): an inline box's
		# background and borders, then what is in it, so text before a
		# box is under its background and shadow (box-shadow-overlapping-001);
		# its nodes are in tree order, an outer box's first (an inner
		# box's background covers its outer box's: inline-formatting-context-002)
		n := len ln.frags;
		ord := array[n] of ref Frag;
		key := array[n] of int;
		m := 0;
		for(k := 0; k < n; k++) {
			f := ln.frags[k];
			if(!fadeok(f, b) || !posok(f, b))
				continue;
			c := 2 * f.box.node + 1;
			if(f.kind == Fspan)
				c--;	# before its own content
			j := m++;
			for(; j > 0 && key[j-1] > c; j--) {
				ord[j] = ord[j-1];
				key[j] = key[j-1];
			}
			ord[j] = f;
			key[j] = c;
		}
		ofl := linefl;
		obase := lineflbase;
		(odb, odf) := (decobase, decoface);
		(decobase, decoface) = (o.y + ln.base, face(b.st));
		for(k = 0; k < m; k++) {
			f := ord[k];
			linefl = ln.fl;
			if(f.box == b && f.kind == Ftext && f.first == 2)
				linefl = nil;	# the ellipsis line-clamp puts in, in the block's own colour (block-ellipsis-007); text-overflow's is the line's (text-overflow-ellipsis-multiline-001)
			lineflbase = b.st.color;
			case f.kind {
			Fspan =>
				if(f.box.st.visibility == Style->Vvisible)
					paintspan(dst, f, o, ln);
			Ftext =>
				if(f.box.st.visibility == Style->Vvisible && (f.box.kind != Kmarker || markerlayer(b, f) == nil))
					painttext(dst, f, o);
			Fatomic =>
				if(!islayer(f.box)) {
					opfx := paintfx;
					paintfx += f.fx - f.wfx;	# its text where the line's glyphs would have it
					(ofo, opo) := (fadeonly, posonly);
					(fadeonly, posonly) = (nil, nil);	# (its own lines are all its own)
					adb := decobase;
					decobase = -1 << 30;	# (and its decorations: those its lines give it)
					paintflow(dst, f.box, o, clip, canvasbg);
					decobase = adb;
					(fadeonly, posonly) = (ofo, opo);
					paintfx = opfx;
				}
			}
		}
		linefl = ofl;
		lineflbase = obase;
		(decobase, decoface) = (odb, odf);
	}
}

# the ::first-line's background: an inline box round the line's
# content, the font's ascent and descent about the baseline, under
# the inline boxes in it (CSS 2.2 §5.12.1; c25-pseudo-elmnt-000)
paintflbg(dst: ref Image, b: ref Box, ln: ref Line, o: Point)
{
	x0 := 1 << 30;
	x1 := -(1 << 30);
	fc: ref Fonts->Typeface;
	for(k := 0; k < len ln.frags; k++) {
		f := ln.frags[k];
		if(f.kind == Ftext && f.text == "")
			continue;	# an absolutely positioned box's place
		if(f.x < x0)
			x0 = f.x;
		if(f.x + f.w > x1)
			x1 = f.x + f.w;
		if(fc == nil && f.kind == Ftext)
			fc = f.face;
	}
	if(x1 <= x0 || fc == nil)
		return;
	base := ln.base;
	if(ln.fl.valign == Style->VAtop || ln.fl.valign == Style->VAbottom) {
		# aligned to the line box: its baseline is its own (layline)
		flf := face(ln.fl);
		(fla, fld) := leading(lineheight(ln.fl, flf), flf.ascent, flf.descent);
		if(ln.fl.valign == Style->VAtop)
			base = ln.y + ir(fla);
		else
			base = ln.y + ln.h - ir(fld);
	}
	y0 := o.y + base - ir(fc.ascent);
	r := Rect((o.x + x0, y0), (o.x + x1, y0 + ir(fc.ascent + fc.descent)));	# (its height rounded once, as an inline box's)
	if(visible(ln.fl.bgcolor))
		dst.draw(r, colorimg(ln.fl.bgcolor), nil, (0, 0));
	if(ln.fl.bg != nil) {
		# its images, on the line's box: one with the line's style and
		# no edges of its own (background-image-first-line)
		tb := ref *b;
		tb.st = ln.fl;
		(tb.bt, tb.br, tb.bb, tb.bl) = (0, 0, 0, 0);
		(tb.pt, tb.pr, tb.pb, tb.pl) = (0, 0, 0, 0);
		oc := dst.clipr;
		dst.clipr = intersect(oc, r);
		for(i := len ln.fl.bg - 1; i >= 0; i--)
			if(ln.fl.bg[i].img != nil)
				paintbg(dst, tb, r, ln.fl.bg[i]);
		dst.clipr = oc;
	}
}

hasatomic(ln: ref Line): int
{
	for(k := 0; k < len ln.frags; k++)
		if(ln.frags[k].kind == Fatomic)
			return 1;
	return 0;
}

paintspan(dst: ref Image, f: ref Frag, o: Point, ln: ref Line)
{
	if(textmask)
		return;
	b := f.box;
	st := b.st;
	if(linefl != nil && linefl.color != st.color && st.color == lineflbase) {
		# in the first line, its colour the line's: currentcolor in its
		# background and borders is that (linear-gradient-currentcolor-first-line)
		b = ref *b;
		st = ref *st;
		st.color = linefl.color;
		if((bk := st.bkeep) != nil) {	# its borders of currentcolor too (currentcolor-003)
			if(bk[4] == Style->Ccurrent) st.bct = st.color;
			if(bk[5] == Style->Ccurrent) st.bcr = st.color;
			if(bk[6] == Style->Ccurrent) st.bcb = st.color;
			if(bk[7] == Style->Ccurrent) st.bcl = st.color;
		}
		b.st = st;
	}
	x0 := o.x + f.x;
	if(leftedge(f))
		x0 += b.ml;
	x1 := o.x + f.x + f.w;
	if(rightedge(f))
		x1 -= b.mr;
	r := Rect((x0, o.y + f.y), (x1, o.y + f.y + f.h));
	if(len st.shadows > 0) {
		# the shadow of the unbroken box, sliced at the fragment's
		# ends (Break 3 §5.1: slice-inline-fragmentation-001)
		oclip := dst.clipr;
		cr := oclip;
		br := r;	# the box as if unbroken: it goes on past the ends that are not its own
		if(!leftedge(f)) {
			if(r.min.x > cr.min.x)
				cr.min.x = r.min.x;
			br.min.x -= 1000;
		}
		if(!rightedge(f)) {
			if(r.max.x < cr.max.x)
				cr.max.x = r.max.x;
			br.max.x += 1000;
		}
		dst.clipr = cr;
		paintshadows(dst, b, br);
		dst.clipr = oclip;
	}
	ck := bgclip(st);
	if(ck == Style->BOXtext || ck == Style->BOXborderarea)
		maskedspan(dst, f, o, ln, r, ck);
	else
		spanbackground(dst, b, r);
	if(len st.shadows > 0)
		paintinsetshadows(dst, b, r);
	side(dst, Rect(r.min, (r.max.x, r.min.y + b.bt)), b.bt, st.bct, st.bst, 0, 1);
	side(dst, Rect((r.min.x, r.max.y - b.bb), r.max), b.bb, st.bcb, st.bsb, 0, 0);
	if(leftedge(f))
		side(dst, Rect(r.min, (r.min.x + b.bl, r.max.y)), b.bl, st.bcl, st.bsl, 1, 1);
	if(rightedge(f))
		side(dst, Rect((r.max.x - b.br, r.min.y), r.max), b.br, st.bcr, st.bsr, 1, 0);
}

spanbackground(dst: ref Image, b: ref Box, r: Rect)
{
	st := b.st;
	if(visible(st.bgcolor))
		dst.draw(r, colorimg(st.bgcolor), nil, (0, 0));
	for(i := len st.bg - 1; i >= 0; i--)
		if(st.bg[i].img != nil)
			paintbg(dst, b, r, st.bg[i]);
}

# an inline box's fragment with background-clip: text or border-area:
# as maskedbackground, the text being the line's fragments inside the
# box (clip-text-inline)
maskedspan(dst: ref Image, f: ref Frag, o: Point, ln: ref Line, r: Rect, ck: int)
{
	b := f.box;
	(lr, ok) := dst.clipr.clip(r);
	if(!ok || !rectok(lr))
		return;
	layer := display.newimage(lr, Draw->RGBA32, 0, Draw->Transparent);
	m := display.newimage(lr, Draw->GREY8, 0, Draw->Black);
	if(layer == nil || m == nil)
		return;
	spanbackground(layer, b, r);
	if(ck == Style->BOXborderarea)
		borderareamask(m, b, r, leftedge(f), rightedge(f));
	else {
		textmask++;
		for(k := 0; k < len ln.frags; k++) {
			g := ln.frags[k];
			if(g == f || !within(g.box, b))
				continue;
			case g.kind {
			Ftext =>
				painttext(m, g, o);
			Fatomic =>
				paintflow(m, g.box, o, lr, nil);
			}
		}
		textmask--;
	}
	dst.draw(lr, layer, m, lr.min);
}

linefl: ref St;	# the ::first-line style of the line being painted, if any
pfxbox: ref Box;	# the box whose pfx paintfx has last taken in
paintfx: real;	# how far past where the boxes being painted are their glyphs go, a fraction of a pixel: an inline-block's on its line, a cell's after rounded columns (Box.pfx)
lineflbase: int;	# and the block's own colour: text of another colour has its own (display-contents-first-line-002)

painttext(dst: ref Image, f: ref Frag, o: Point)
{
	st := f.box.st;
	if(linefl != nil && linefl.color != st.color && st.color == lineflbase) {
		# the first line's colour (its other properties are not honoured yet)
		st = ref *st;
		st.color = linefl.color;
	}
	if(f.box.kind == Kmarker && f.box.img != nil) {
		if(!textmask) {
			p := Point(o.x + f.x, o.y + f.base - f.box.ih);
			im := f.box.img;
			if(im.r.dx() != f.box.iw || im.r.dy() != f.box.ih)
				im = scale(im, f.box.iw, f.box.ih);
			if(im != nil)
				dst.draw(Rect(p, p.add(Point(f.box.iw, f.box.ih))), im, nil, im.r.min);
		}
		return;
	}
	if(f.text == "")
		return;	# an absolutely positioned box's place
	if(f.text == " " || f.text == "\t")
		return paintdeco(dst, f, o);
	if(f.box.kind == Kmarker && f.face != nil && !st.listglyph && (st.liststyle == "disc" || st.liststyle == "circle" || st.liststyle == "square") && symbolmarker(f.box)) {
		# a bullet is a shape, not the font's glyph: Blink's, a side of
		# half two-thirds of the ascent, down half again the rest of it
		# (outside-marker-with-float-in-content)
		a := int f.face.ascent;
		sz := (a*2/3 + 1)/2;
		if(sz < 1)
			sz = 1;
		x0 := o.x + f.x;
		if(!st.listinside)
			x0++;
		y0 := o.y + f.base - a + 3*(a - a*2/3)/2;
		col := display.white;
		if(!textmask && st.textfill != Style->Ccurrent)
			col = colorimg(st.textfill);	# -webkit-text-fill-color (marker-webkit-text-fill-color)
		else if(!textmask)
			col = colorimg(st.color);
		r := Rect((x0, y0), (x0 + sz, y0 + sz));
		case st.liststyle {
		"square" =>
			dst.draw(r, col, nil, (0, 0));
		"disc" =>
			dst.fillellipse(Point(x0 + sz/2, y0 + sz/2), (sz-1)/2, (sz-1)/2, col, (0, 0));
		* =>
			dst.ellipse(Point(x0 + sz/2, y0 + sz/2), (sz+1)/2, (sz+1)/2, 0, col, (0, 0));	# its stroke outside the disc's edge
		}
		return;
	}
	fc := f.face;
	p := Point(o.x + f.x, o.y + f.base);
	fx := f.fx - f.wfx + paintfx;
	text := visual(f);
	frtl := f.level % 2 && !revltr(f.text);
	if(textmask) {
		# into a mask: the glyphs and decorations, whatever the colour
		drawtext(dst, fc, p, fx, text, display.white, st.letterspacing, frtl);
		paintdeco(dst, f, o);
		return;
	}
	for(i := 0; i < len st.textshadows; i++) {
		s := st.textshadows[i];
		if(visible(s.color))
			drawtext(dst, fc, p.add(Point(int s.x, int s.y)), fx, text, colorimg(s.color), st.letterspacing, frtl);
	}
	# the glyphs in -webkit-text-fill-color, which is color unless set
	# (Vue's gradient heading: transparent, its background clipped to
	# the text; it was drawn over in its colour)
	fill := st.color;
	if(st.textfill != Style->Ccurrent)
		fill = st.textfill;
	# underlines and overlines under the glyphs, line-through over them
	# (CSS 2.2 Appendix E; painting-order-underline-001)
	paintdeco1(dst, f, o, Style->TDunder|Style->TDover);
	if(visible(fill))
		drawtext(dst, fc, p, fx, text, colorimg(fill), st.letterspacing, frtl);
	paintdeco1(dst, f, o, Style->TDthrough);
}

drawtext(dst: ref Image, fc: ref Typeface, p: Point, dx: real, s: string, c: ref Image, ls: real, rtl: int)
{
	if(ls == 0.0) {
		fc.drawat(dst, p, dx, s, c, rtl);
		return;
	}
	# spaced out: a typographic character unit (a base and its
	# combining marks, shaped together) at a time, the last one
	# leftmost if rtl, kerned against the next as tw measures it
	# (Text 3 §8.2; letter-spacing-combining-mark-001)
	x := real p.x + dx;
	cl := cursiveruns(clusters(s), s);
	n := len cl;
	for(i := 0; i < n; i++) {
		k := i;
		if(rtl)
			k = n - 1 - i;
		(a, e) := cl[k];
		x += fc.drawat(dst, Point(p.x, p.y), x - real p.x, s[a:e], c, rtl);
		if(!ignorable(s[a]) && !cursive(s[a]))
			x += ls;
		if(i + 1 < n && !fc.nokern) {
			if(rtl) {
				(pa, nil) := cl[k-1];
				x += fc.kernpair(s[pa], s[a]);
			} else {
				(na, nil) := cl[k+1];
				x += fc.kernpair(s[e-1], s[na]);
			}
		}
	}
}

# s's typographic character units: each base with the marks after it
# (grapheme cluster extenders), as (start, end)
clusters(s: string): array of (int, int)
{
	r := array[len s] of (int, int);
	n := 0;
	for(i := 0; i < len s; ) {
		j := i + 1;
		while(j < len s && clusterext(s[j]))
			j++;	# (a vowel sign too: letter-spacing-ligatures-004)
		r[n++] = (i, j);
		i = j;
	}
	return r[0:n];
}

# a letter of a cursive script, or what joins them: no letter spacing
# on it, and its run shaped whole, as Blink has it (Text 3 §8.2.1;
# letter-spacing-ligatures-005)
cursive(c: int): int
{
	if(c < 16r600)
		return 0;
	j := bidi->joining(c);
	return j == Bidi->JD || j == Bidi->JR || j == Bidi->JL || j == Bidi->JC;
}

# the clusters cl of s with each run of cursive ones made one
cursiveruns(cl: array of (int, int), s: string): array of (int, int)
{
	r := array[len cl] of (int, int);
	n := 0;
	for(i := 0; i < len cl; i++) {
		(a, e) := cl[i];
		if(n > 0 && cursive(s[a]) && cursive(s[r[n-1].t0])) {
			r[n-1].t1 = e;
			continue;
		}
		r[n++] = (a, e);
	}
	return r[0:n];
}

combining(c: int): int
{
	return c >= 16r300 && c <= 16r36F || c >= 16r1AB0 && c <= 16r1AFF || c >= 16r1DC0 && c <= 16r1DFF ||
		c >= 16r20D0 && c <= 16r20FF || c >= 16rFE20 && c <= 16rFE2F;
}

# The width of s as drawn: shaped, or, with letter-spacing ls, a
# character at a time (no ligatures, as browsers draw spaced-out text,
# CSS Text 3 §8.2) and kerned, as drawtext draws it.  Measured shaped
# and drawn unkerned, GitHub's "Tools and" lost its space to the
# T-o kern its first word did not get.  The spacing itself is the
# caller's to add.
# how many of s's characters take letter spacing: not the default
# ignorable ones, drawn as nothing (the bidi controls, the joiners:
# Text 3 §8.2; bidi-005b)
# word-separator characters other than the space (Text 3 §7.1)
wordsep(c: int): int
{
	return c == 16rA0 || c == 16r1361 || c == 16r10100 || c == 16r10101 || c == 16r1039F || c == 16r1091F;
}

hassep(s: string): int
{
	for(i := 0; i < len s; i++)
		if(wordsep(s[i]))
			return 1;
	return 0;
}

noignorable(s: string): string
{
	for(i := 0; i < len s; i++)
		if(ignorable(s[i])) {
			r := s[0:i];
			for(; i < len s; i++)
				if(!ignorable(s[i]))
					r[len r] = s[i];
			return r;
		}
	return s;
}

spacedn(s: string): int
{
	n := 0;
	for(i := 0; i < len s; i++)
		if(!ignorable(s[i]) && !(i > 0 && clusterext(s[i])) && !cursive(s[i]))
			n++;	# (a combining mark is one unit with its base)
	return n;
}

tw(fc: ref Typeface, s: string, ls: real): real
{
	if(len s == 1 && ignorable(s[0]))
		return 0.0;	# a bidi control alone, say: no glyph, not a missing one's (bidi-005)
	if(ls == 0.0 || len s <= 1)
		return fc.width(s);
	w := 0.0;
	cl := cursiveruns(clusters(s), s);
	for(i := 0; i < len cl; i++) {
		(a, e) := cl[i];
		w += fc.width(s[a:e]);
		if(i + 1 < len cl && !fc.nokern) {
			(na, nil) := cl[i+1];
			w += fc.kernpair(s[e-1], s[na]);
		}
	}
	return w;
}

paintdeco(dst: ref Image, f: ref Frag, o: Point)
{
	paintdeco1(dst, f, o, ~0);
}

# The decorations a block container gives its inline content are drawn
# at its lines' baseline, whatever the vertical-align of the boxes the
# text is in (Text Decoration 3 §2.1, the decorating box's position;
# text-decoration-va-length-001): their bits again, shifted by this
BLOCKDECO: con 4;
decobase := -1 << 30;	# the baseline of the line being painted, or none
decoface: ref Typeface;	# and its block's face, which places and sizes them

paintdeco1(dst: ref Image, f: ref Frag, o: Point, which: int)
{
	d := f.deco | f.box.st.decoration;
	if(f.box.kind == Ktext)
		d = f.deco;
	bd := (d >> BLOCKDECO) & which;
	d &= which & 16rf;
	if(decobase != -1 << 30 && bd != 0)
		d &= ~bd;	# drawn below (an inline box's own decoration of the same line too, as one)
	else
		bd = 0;
	if(d == 0 && bd == 0 || f.w <= 0)
		return;
	fc := f.face;
	c := f.decocolor;
	if(c == Style->Ccurrent || c == 0)
		c = f.box.st.color;
	if(d != 0)
		decolines(dst, fc, c, o.x + f.x, o.x + f.x + f.w, o.y + f.base, d);
	if(bd != 0)
		decolines2(dst, fc, decoface, c, o.x + f.x, o.x + f.x + f.w, decobase, bd);
}

decolines(dst: ref Image, fc: ref Typeface, c, x0, x1, base, d: int)
{
	decolines2(dst, fc, fc, c, x0, x1, base, d);
}

# the lines' thickness the text's face's, the overline and line-through
# placed by pf's (the decorating block's: text-decoration-va-length-001)
decolines2(dst: ref Image, fc, pf: ref Typeface, c, x0, x1, base, d: int)
{
	if(pf == nil)
		pf = fc;
	t := int (fc.size / 14.0);
	if(t < 1)
		t = 1;
	img := colorimg(c);
	if(textmask)
		img = display.white;
	if(d & Style->TDunder) {
		# below the baseline by half the thickness, at least a pixel
		# (Blink's ComputeUnderlineOffsetAuto)
		y := base + max(1, (t + 1) / 2);
		dst.draw(Rect((x0, y), (x1, y + t)), img, nil, (0, 0));
	}
	if(d & Style->TDover) {
		y := base - int pf.ascent;
		dst.draw(Rect((x0, y), (x1, y + t)), img, nil, (0, 0));
	}
	if(d & Style->TDthrough) {
		y := base - int (pf.size * 0.3);
		dst.draw(Rect((x0, y), (x1, y + t)), img, nil, (0, 0));
	}
}

# ---- finding things ----

boxat(root: ref Box, p: Point): (int, ref Box)
{
	setdoc(root);
	# sticky boxes where the last paint showed them: a click on BBC's
	# header, stuck at the top, was taken for what scrolled under it
	stickscroll(scrolled.y);
	painted = root;
	rootorg = Point(root.x, root.y);
	claimed = nil;
	claimedabs = nil;
	claimfixed(root, root);
	n: int;
	b: ref Box;
	{
		(n, b) = hitctx(root, Point(0, 0), noclip, p);
	} exception e {
	"*" =>
		unstick();
		claimed = nil;
	claimedabs = nil;
		painted = nil;
		raise e;
	}
	unstick();
	claimed = nil;
	claimedabs = nil;
	painted = nil;
	# an anonymous box (a block around inline content, an anonymous
	# table part) is no element: what was clicked is the element it
	# belongs to (github.com's file list: grid cells' anonymous blocks)
	for(k := b; n == 0 && k != nil; k = k.parent)
		if(k.node != 0) {
			n = k.node;
			b = k;
		}
	return (n, b);
}

# What is under p in b as a stacking context (or a layer of one), in
# the order paintctx paints it, topmost first: its layers with z-index
# 0 or more, the last painted first, its flow content, the layers below
# it, its own background.  A link raised by its z-index over a card's
# stretched link or a picture (the Guardian's, NASA's) is clicked, not
# what it is painted over.  o is b's parent's border-box origin.
hitctx(b: ref Box, o: Point, clip: Rect, p: Point): (int, ref Box)
{
	st := b.st;
	if(st.position == Style->Pfixed) {
		# against the viewport the last paint showed, in page
		# coordinates (viewport is the screen's)
		o = o.add(scrolled);
		clip = noclip;
		if(rectok(viewport))
			clip = Rect(scrolled, scrolled.add(viewport.max.sub(viewport.min)));
	}
	fo := o;	# where findin takes it from: it moves it by a translation itself
	if(st.translated && st.tfs == nil)	# drawn moved, so clicked moved (a drawer off-screen by translateX(-100%))
		o = o.add(Point(res(st.tx, b.w), res(st.ty, b.h)));
	r := Rect((o.x + b.x, o.y + b.y), (o.x + b.x + b.w, o.y + b.y + b.h));
	if(st.clipinset != nil) {
		ins := st.clipinset;
		cr := Rect((r.min.x + ir(ins[3].resolve(real b.w)), r.min.y + ir(ins[0].resolve(real b.h))),
			(r.max.x - ir(ins[1].resolve(real b.w)), r.max.y - ir(ins[2].resolve(real b.h))));
		clip = intersect(clip, cr);
	}
	if(!p.in(clip))
		return (0, nil);
	layers: list of ref Lyr;
	if(isctx(b))
		layers = revlayers(sortlayers(collectlayers(b, r.min, noclip, nil)));
	inner := innerclip(b, r, clip);
	for(l := layers; l != nil; l = tl l)
		if((hd l).z >= 0 && (hd l).lb == nil) {	# (a positioned inline box's content is found in its block's lines)
			(n, x) := hitctx((hd l).box, (hd l).o, layerclip(inner, hd l), p);
			if(x != nil)
				return (n, x);
		}
	(hn, hx, nil) := findin(b, p, fo);
	if(hx != nil && hx != b)
		return (hn, hx);
	for(l = layers; l != nil; l = tl l)
		if((hd l).z < 0 && (hd l).lb == nil) {
			(n, x) := hitctx((hd l).box, (hd l).o, layerclip(inner, hd l), p);
			if(x != nil)
				return (n, x);
		}
	return (hn, hx);
}

revlayers(l: list of ref Lyr): list of ref Lyr
{
	r: list of ref Lyr;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# What is under p in b's flow, and whether it is more than an in-flow
# block's background: such a hit is weak, and anything painted over it
# wins, wherever it is in the tree (a float overhanging the end of its
# own section is over the next section's background: Wikipedia's
# infobox links were taken for that section).  Layers are not here:
# hitctx has them, in their stacking context's order; a stacking
# context in the flow is hit as hitctx hits one.
findin(b: ref Box, p, o: Point): (int, ref Box, int)
{
	st := b.st;
	if(st.translated && st.tfs == nil)	# drawn moved, so clicked moved
		o = o.add(Point(res(st.tx, b.w), res(st.ty, b.h)));
	r := Rect((o.x + b.x, o.y + b.y), (o.x + b.x + b.w, o.y + b.y + b.h));
	org := r.min;
	if(clipshit(b) && !p.in(r))
		return (0, nil, 0);	# what overflows a clipping box is not there to click (an sr-only heading's text)
	if(mcs != nil && (mc := mcof(b)) != nil && mc.n > 1)
		p = mcmap(mc, org, p);	# where the flow has what its column shows
	weak: ref Box;
	wn := 0;
	if(b.lines != nil) {
		# floats are kids of a box whose content is lines, painted over
		# its backgrounds: looked at first (python.org's network bar is
		# floated list items holding the links)
		for(fi := len b.kids - 1; fi >= 0; fi--) {
			k := b.kids[fi];
			if(!isfloat(k) || isabs(k) || islayer(k))
				continue;
			(n, x, strong) := flowkid(k, p, org);
			if(x != nil && strong)
				return (n, x, 1);
			if(x != nil && weak == nil)
				(wn, weak) = (n, x);
		}
		# the most specific thing under the point: text or an atomic
		# box first, else the smallest inline box around it.  An inline
		# box's span fragment follows its content in the line, so taking
		# the last fragment that held the point found the outermost box:
		# a link inside a span was never clicked (news.ycombinator.com,
		# 2 of its 199 links)
		span: ref Frag;
		for(i := 0; i < len b.lines; i++) {
			ln := b.lines[i];
			for(k := len ln.frags - 1; k >= 0; k--) {
				f := ln.frags[k];
				fr := Rect((org.x + f.x, org.y + f.y), (org.x + f.x + f.w, org.y + f.y + f.h));
				if(f.kind == Fatomic) {
					if(islayer(f.box))
						continue;
					(n, x, nil) := flowkid(f.box, p, org);
					if(x != nil)
						return (n, x, 1);
					continue;
				}
				if(!p.in(fr) || !hittable(f.box))
					continue;
				if(f.kind != Fspan)
					return (f.box.node, f.box, 1);
				if(span == nil || f.w * f.h < span.w * span.h)
					span = f;
			}
		}
		if(span != nil)
			return (span.box.node, span.box, 1);
	} else {
		# floats first: they are painted over the in-flow blocks beside
		# them, whose boxes reach across (an infobox's links were taken
		# for the paragraph beside it)
		for(pass := 0; pass < 2; pass++)
			for(i := len b.kids - 1; i >= 0; i--) {
				k := b.kids[i];
				if(isabs(k) || islayer(k) || isfloat(k) != (pass == 0))
					continue;
				(n, x, strong) := flowkid(k, p, org);
				if(x != nil && strong)
					return (n, x, 1);
				if(x != nil && weak == nil)
					(wn, weak) = (n, x);
			}
	}
	# inside a float, a positioned or an atomic box, its background is
	# over what is in flow around it, and so is what is on it
	over := isfloat(b) || ispositioned(b) || b.inl || b.kind == Kreplaced;
	if(weak != nil)
		return (wn, weak, over);
	if(p.in(r) && hittable(b))
		return (b.node, b, over);
	return (0, nil, 0);
}

# k in its parent's flow, the parent's border box at o: a stacking
# context of its own (opacity, isolation, contain: paint) is hit as
# one, its own layers in their order
flowkid(k: ref Box, p, o: Point): (int, ref Box, int)
{
	if(!ownctx(k.st))
		return findin(k, p, o);
	(n, x) := hitctx(k, o, noclip, p);
	if(x == nil)
		return (0, nil, 0);
	strong := x != k || isfloat(k) || k.inl || k.kind == Kreplaced;
	return (n, x, strong);
}

# a box a click can land on: visible, and not pointer-events: none
# (its descendants may be either way: both properties are inherited
# and can be set back)
hittable(b: ref Box): int
{
	return b.st.visibility == Style->Vvisible && b.st.pointer;
}

# a box whose overflow is clipped: nothing of it is hit outside it (the
# root's and the body's overflow is the viewport's).  Known by their
# tags, as innerclip knows them: an absolutely positioned box's parent
# is its containing block, so one placed against the root looked like
# the body, and GitHub's screen-reader headings (1px, overflow hidden)
# took the clicks on the links under the text they hide.
clipshit(b: ref Box): int
{
	if(b.parent == nil || istag(b, Dom->Thtml) || firstbody(b))
		return 0;
	return b.st.overflowx != Style->Ovisible || b.st.overflowy != Style->Ovisible;
}

# The boxes of the tree built last, by node: a page's scripts ask where
# its elements are hundreds of times (getBoundingClientRect, observers),
# and each asked walked every box (JSTOR's search results, 534 times).
# Only build changes which boxes a tree has, so an index made after it
# holds until the next.  One value, swapped whole, as sessions share
# this module.
Index: adt {
	root:	ref Box;
	gen:	int;
	a:	array of list of ref Box;
};
index: ref Index;
nbuilt := 0;	# builds so far

boxes(root: ref Box, n: int): list of ref Box
{
	setdoc(root);
	x := index;
	if(x == nil || x.root != root || x.gen != nbuilt){
		x = ref Index(root, nbuilt, nil);
		x.a = array[maxnode(root, 0) + 1] of list of ref Box;
		indexed(root, x.a);
		index = x;
	}
	if(n < 0 || n >= len x.a)
		return nil;
	return x.a[n];
}

maxnode(b: ref Box, m: int): int
{
	if(b.node > m)
		m = b.node;
	if(b.orth != nil)
		m = maxnode(b.orth, m);
	for(i := 0; i < len b.kids; i++)
		m = maxnode(b.kids[i], m);
	return m;
}

# each node's boxes as collect gives them
indexed(b: ref Box, a: array of list of ref Box)
{
	# an orthogonal shell's content first: the shell, in its parent's
	# frame, is then the element's first box
	if(b.orth != nil)
		indexed(b.orth, a);
	if(b.node >= 0 && b.kind != Ktext)
		a[b.node] = b :: a[b.node];
	for(i := 0; i < len b.kids; i++)
		indexed(b.kids[i], a);
}

kindnames := array[] of {"block", "inline", "text", "br", "replaced", "flex", "grid", "table", "row", "cell", "marker"};

dump(root: ref Box): string
{
	setdoc(root);
	return dumpbox(root, "", Point(0, 0));
}

dumpbox(b: ref Box, ind: string, o: Point): string
{
	x := o.x + b.x;
	y := o.y + b.y;
	k := kindnames[b.kind];
	if(b.inl && b.kind != Kinline && b.kind != Ktext && b.kind != Kbr)
		k = "inline-" + k;
	s := sys->sprint("%s%s %d %d %d %d %d\n", ind, k, b.node, x, y, b.w, b.h);
	if(b.lines != nil) {
		for(i := 0; i < len b.lines; i++) {
			ln := b.lines[i];
			s += sys->sprint("%s  line %d %d\n", ind, y + ln.y, ln.h);
			for(j := 0; j < len ln.frags; j++) {
				f := ln.frags[j];
				case f.kind {
				Ftext =>
					s += sys->sprint("%s    text %d %d %d %d \"%s\"\n", ind, x + f.x, y + f.y, f.w, f.h, f.text);
				Fatomic =>
					s += dumpbox(f.box, ind + "    ", Point(x, y));
				Fspan =>
					s += sys->sprint("%s    span %d %d %d %d %d %d%d\n", ind, f.box.node, x + f.x, y + f.y, f.w, f.h, f.first, f.last);
				}
			}
		}
	} else
		for(i := 0; i < len b.kids; i++)
			if(!isabs(b.kids[i]))
				s += dumpbox(b.kids[i], ind + "  ", Point(x, y));
	for(pl := revboxes(b.pos); pl != nil; pl = tl pl)
		s += dumpbox(hd pl, ind + "  ", Point(x, y));
	return s;
}

# ---- multi-column layout (CSS Multicol 1) ----
# A multicol container's content is laid out once in a column as wide
# as one of its columns, then balanced: the flow is cut, between its
# lines and unbreakable boxes, into as many pieces as columns, and each
# piece is painted (and found by a click) in its column.

Mc: adt {
	box:	ref Box;
	n:	int;		# columns
	w, g:	int;		# column width, gap
	starts:	array of int;	# where in the flow (b's border box) each column begins
	colh:	int;		# the columns' height
};
mcs: list of ref Mc;
mcbusy: ref Box;

ismc(b: ref Box): int
{
	st := b.st;
	return b.kind == Kblock && (st.colcount > 0 || st.colwidth.kind != Style->Lauto) && !hasspanner(b);
}

# a spanner in b's flow (column-span: all): not cut into columns
hasspanner(b: ref Box): int
{
	for(i := 0; i < len b.kids; i++) {
		k := b.kids[i];
		if(k.inl || isabs(k) || isfloat(k))
			continue;
		if(k.st.colspan || k.kind == Kblock && !ismc0(k) && k.st.overflowy == Style->Ovisible && hasspanner(k))
			return 1;
	}
	return 0;
}

ismc0(b: ref Box): int
{
	return b.st.colcount > 0 || b.st.colwidth.kind != Style->Lauto;
}

# is b a multicol container cut into columns?
mcon(b: ref Box): int
{
	return mcs != nil && (mc := mcof(b)) != nil && mc.n > 1;
}

mcof(b: ref Box): ref Mc
{
	if(mcs == nil)
		return nil;
	for(l := mcs; l != nil; l = tl l)
		if((hd l).box == b)
			return hd l;
	return nil;
}

mcdrop(b: ref Box)
{
	r: list of ref Mc;
	for(l := mcs; l != nil; l = tl l)
		if((hd l).box != b)
			r = hd l :: r;
	mcs = r;
}

# the number of columns and their width in u (Multicol 1 §3.4)
mccols(b: ref Box, u: int): (int, int, int)
{
	st := b.st;
	g := 0;
	if(st.colgap.kind != Style->Lnormal)
		g = res(st.colgap, u);
	else
		g = ir(st.fontsize);	# normal: 1em
	if(g < 0)
		g = 0;
	n := st.colcount;
	cw := -1;
	if(st.colwidth.kind == Style->Lpx)
		cw = res(st.colwidth, u);
	if(cw >= 0) {
		if(cw < 1)
			cw = 1;
		m := (u + g) / (cw + g);
		if(m < 1)
			m = 1;
		if(n == 0 || m < n)
			n = m;
	}
	if(n < 1)
		n = 1;
	w := (u - (n - 1) * g) / n;
	if(w < 0)
		w = 0;
	return (n, w, g);
}

# does k draw anything of its own (and so goes to a column whole)?
mcdecorated(k: ref Box): int
{
	if(k.bt + k.bb + k.bl + k.br > 0)
		return 1;
	if(visible(k.st.bgcolor))
		return 1;
	for(i := 0; i < len k.st.bg; i++)
		if(k.st.bg[i] != nil && k.st.bg[i].img != nil)
			return 1;
	return 0;
}

# the pieces the flow may be cut between, each (top, bottom, cut) in
# b's border box, in order; cut is 1 for a block that may itself be cut
# where a column ends (a block box with nothing in it to keep whole:
# CSS Fragmentation 3 §4.4), 0 for a line or a monolithic box
mcatoms(p: ref Box, oy: int, acc: list of (int, int, int)): list of (int, int, int)
{
	if(len p.lines > 0) {
		# its lines, and the floats among them, in order of their tops
		fl: list of ref Box;
		for(i := 0; i < len p.kids; i++)
			if((k := p.kids[i]).kind == Kblock && isfloat(k) && !isabs(k))
				fl = k :: fl;
		fl = revboxes(fl);
		for(i = 0; i < len p.lines; i++) {
			ln := p.lines[i];
			for(; fl != nil && (hd fl).y <= ln.y; fl = tl fl)
				acc = mcfloat(hd fl, oy, acc);
			acc = (oy + ln.y, oy + ln.y + ln.h, 0) :: acc;
		}
		for(; fl != nil; fl = tl fl)
			acc = mcfloat(hd fl, oy, acc);
		return acc;
	}
	for(i := 0; i < len p.kids; i++) {
		k := p.kids[i];
		if(k.inl || isabs(k))
			continue;
		y0 := oy + k.y;
		# (overflow: clip makes no scroller, and so nothing monolithic)
		vis := (k.st.overflowy == Style->Ovisible || k.st.overflowy == Style->Oclip) &&
			(k.st.overflowx == Style->Ovisible || k.st.overflowx == Style->Oclip);
		# a block with lines or blocks in it is cut between them, one
		# with nothing in it anywhere (CSS Fragmentation 3 §4.4); its
		# decorations are cut with it (box-decoration-break: slice)
		blk := k.kind == Kblock && !isfloat(k) && !ismc(k) && vis && !k.st.brkavoid;
		if(k.st.wmode != Style->WMhtb || k.st.xposed)
			blk = blk && !mcdecorated(k);	# (a vertical multicol's blocks stay whole: vrl-ltr-ltr-in-multicols)
		inflow := 0;	# blocks or floats in it
		for(j := 0; j < len k.kids && !inflow; j++)
			inflow = !k.kids[j].inl && !isabs(k.kids[j]);
		if(blk && (len k.lines > 1 || len k.lines == 1 && (mcdecorated(k) || inflow) || len k.lines == 0 && inflow)) {
			acc = mcatoms(k, y0, acc);
			# its bottom padding and border, after its content, in
			# the column with its end (floats-clear-multicol-balancing-000)
			if((e := k.pb + k.bb) > 0)
				acc = (y0 + k.h - e, y0 + k.h, 0) :: acc;
		} else
			acc = (y0, y0 + k.h, (blk || isfloat(k) && k.kind == Kblock && vis) && len k.lines == 0 && !inflow) :: acc;	# an empty float cut too (floats-clear-multicol-000)
	}
	return acc;
}

# a float among lines, its border box at oy + k.y: cut if there is nothing in it
mcfloat(k: ref Box, oy: int, acc: list of (int, int, int)): list of (int, int, int)
{
	vis := (k.st.overflowy == Style->Ovisible || k.st.overflowy == Style->Oclip) &&
		(k.st.overflowx == Style->Ovisible || k.st.overflowx == Style->Oclip);
	return (oy + k.y, oy + k.y + k.h, vis && len k.lines == 0 && len k.kids == 0) :: acc;
}

# where each column starts if they are h high, at most n of them (any
# number if n < 0), and the height the tallest needs
mcfill(top, h, n: int, a0, a1, cut: array of int): (list of int, int)
{
	s := top;
	sl := top :: nil;
	c := 1;
	colh := 0;
	for(i := 0; i < len a0; i++) {
		while(a1[i] - s > h && (n < 0 || c < n)) {
			if(cut[i])
				s += h;	# a piece that may be cut is cut where the column ends
			else if(a0[i] > s)
				s = a0[i];
			else
				break;
			sl = s :: sl;
			c++;
		}
		if(a1[i] - s > colh)
			colh = a1[i] - s;
	}
	return (sl, colh);
}

# cut the flow into at most n columns of the least height that holds
# them: each column starts at the top of the piece that did not fit.
# A height of its own (or a max-height) caps the columns, and with
# column-fill: auto fills them in turn to it; what does not fit then
# goes to columns past the last (Multicol 1 §7, §8.2)
mcbalance(b: ref Box, n, w, g, cbh: int)
{
	top := b.bt + b.pt;
	rl := mcatoms(b, 0, nil);
	na := 0;
	for(l := rl; l != nil; l = tl l)
		na++;
	a0 := array[na] of int;
	a1 := array[na] of int;
	cut := array[na] of int;
	for(i := na - 1; i >= 0; i--) {
		(a0[i], a1[i], cut[i]) = hd rl;
		rl = tl rl;
	}
	bot := top;
	tall := 0;
	for(i = 0; i < na; i++) {
		if(a1[i] > bot)
			bot = a1[i];
		if(!cut[i] && a1[i] - a0[i] > tall)
			tall = a1[i] - a0[i];
	}
	if(b.st.wmode != Style->WMhtb || b.st.xposed) {
		# a vertical multicol is not laid out across: its blocks
		# stay whole and its height does not cap it
		# (vrl-ltr-ltr-in-multicols)
		for(i = 0; i < na; i++)
			cut[i] = 0;
	}
	lim := -1;
	sh := specheight(b, cbh);
	if(sh < 0 && b.st.maxheight.kind != Style->Lnone)
		sh = spech(b, b.st.maxheight, cbh);
	if(sh >= 0 && b.st.wmode == Style->WMhtb && !b.st.xposed)
		lim = clamph(b, sh, cbh) - vextra(b);
	if(lim == 0)
		lim = 1;
	t := bot - top;
	h := (t + n - 1) / n;
	if(h < tall)
		h = tall;
	if(h < 1)
		h = 1;
	if(lim > 0 && (b.st.colfill || h > lim))
		h = lim;
	else {
		for(iter := 0; iter < 2000; iter++) {
			(cl, nil) := mcfill(top, h, -1, a0, a1, cut);
			if(len cl <= n)
				break;
			# grow to the least height that moves a column's start
			need := -1;
			s := top;
			for(i = 0; i < na; i++) {
				while(a1[i] - s > h) {
					d := a1[i] - s - h;
					if(need < 0 || d < need)
						need = d;
					if(cut[i])
						s += h;
					else if(a0[i] > s)
						s = a0[i];
					else
						break;
				}
			}
			if(need <= 0)
				break;
			h += need;
			if(lim > 0 && h >= lim) {
				h = lim;
				break;
			}
		}
	}
	maxn := n;
	if(lim > 0)
		maxn = -1;	# a height caps them: the rest overflows into more columns
	(sl, colh) := mcfill(top, h, maxn, a0, a1, cut);
	nc := 0;
	for(ll := sl; ll != nil; ll = tl ll)
		nc++;
	starts := array[nc] of int;
	for(i = nc - 1; i >= 0; i--) {
		starts[i] = hd sl;
		sl = tl sl;
	}
	if(lim > 0 && colh > h)
		colh = h;
	mcdrop(b);
	mcs = ref Mc(b, nc, w, g, starts, colh) :: mcs;
	if(specheight(b, cbh) < 0)
		b.h = clamph(b, colh + vextra(b), cbh);
}

# column c's offset from where the flow put its content
mcoff(mc: ref Mc, c: int): Point
{
	b := mc.box;
	cx := c;
	if(b.st.dirrtl)
		cx = mc.n - 1 - c;
	return Point(cx * (mc.w + mc.g), mc.starts[0] - mc.starts[c]);
}

# Lanes running down: their first baseline the highest of each lane's
# first item's, the item with a baseline placed first in it (by its
# margin box: wherever its margins draw it), or their last the lowest of
# each lane's last item's, as a multicol's are its columns'
# (column-grid-lanes-container-baseline-002a, -006a, -006c, -008). An
# item is a lane's first (last) if it covers a part of the lanes no item
# placed before (after) it with a baseline has.
lanesbase(b: ref Box, last: int): (int, int)
{
	ks: list of ref Box;
	for(i := 0; i < len b.kids; i++)
		if(!b.kids[i].inl && !isoof(b.kids[i]))
			ks = b.kids[i] :: ks;
	ka := array[len ks] of ref Box;
	for(i = len ka - 1; i >= 0; i--) {
		ka[i] = hd ks;
		ks = tl ks;
	}
	if(last)	# from the last placed: reversed, by margin-box bottom
		for(i = 0; i < len ka / 2; i++)
			(ka[i], ka[len ka - 1 - i]) = (ka[len ka - 1 - i], ka[i]);
	for(i = 1; i < len ka; i++)	# stable, so in order (reversed) among equals
		for(j := i; j > 0 && lanesbefore(ka[j], ka[j-1], last); j--)
			(ka[j], ka[j-1]) = (ka[j-1], ka[j]);
	ok := 0;
	best := 0;
	taken: list of (int, int);
	for(i = 0; i < len ka; i++) {
		k := ka[i];
		ok1 := 0;
		by := 0;
		if(last)
			(ok1, by) = lastbaseline(k);
		else
			(ok1, by) = firstbaseline(k);
		if(!ok1)
			continue;
		x0 := k.x - k.ml;
		x1 := k.x + k.w + k.mr;
		if(!covered(taken, x0, x1) && (!ok || !last && k.y + by < best || last && k.y + by > best)) {
			best = k.y + by;
			ok = 1;
		}
		taken = (x0, x1) :: taken;
	}
	return (ok, best);
}

# is lanes item a placed before b (after it, for last)?
lanesbefore(a, b: ref Box, last: int): int
{
	if(last)
		return a.y + a.h + a.mb > b.y + b.h + b.mb;
	return a.y - a.mt < b.y - b.mt;
}

# is a lane in [t0, t1) collapsed?
anyshut(shut: array of int, t0, t1: int): int
{
	for(t := t0; t < t1 && t < len shut; t++)
		if(shut[t])
			return 1;
	return 0;
}

# is [x0, x1) covered by the intervals, to within a pixel?
covered(l: list of (int, int), x0, x1: int): int
{
	x0++;
	x1--;
	while(x0 < x1) {
		m := l;
		for(; m != nil; m = tl m)
			if((hd m).t0 <= x0 && x0 < (hd m).t1)
				break;
		if(m == nil)
			return 0;
		x0 = (hd m).t1;
	}
	return 1;
}

# a multicol container's first baseline, the highest of its columns',
# or its last, the lowest, as Chrome has them: each line's, or each
# in-flow child's, taken where its column puts it (the
# column-grid-lanes-container-baseline-* references)
mcbaseline(b: ref Box, mc: ref Mc, last: int): (int, int)
{
	ok := 0;
	best := 0;
	ys: list of int;
	if(b.lines != nil)
		for(i := 0; i < len b.lines; i++)
			ys = b.lines[i].base :: ys;
	else
		for(j := 0; j < len b.kids; j++) {
			k := b.kids[j];
			if(k.inl || isoof(k) || k.st.display == Style->Dtablecaption)
				continue;
			ok1 := 0;
			by := 0;
			if(last)
				(ok1, by) = lastbaseline(k);
			else
				(ok1, by) = firstbaseline(k);
			if(ok1)
				ys = k.y + by :: ys;
		}
	# a column's first baseline is the first in it in flow order, and
	# its last the last, wherever margins put them (-008's reference):
	# ys was made backwards, so it is the order for the last
	r := ys;
	if(!last)
		for(r = nil; ys != nil; ys = tl ys)
			r = hd ys :: r;
	seen := array[mc.n] of {* => 0};
	for(; r != nil; r = tl r) {
		y := hd r;
		c := 0;
		while(c + 1 < mc.n && y >= mc.starts[c+1])
			c++;
		if(seen[c]++)
			continue;
		y -= mc.starts[c] - mc.starts[0];
		if(!ok || last && y > best || !last && y < best)
			best = y;
		ok = 1;
	}
	return (ok, best);
}

# a point in b's columns (b's border box at org) where the flow has it
mcmap(mc: ref Mc, org, p: Point): Point
{
	b := mc.box;
	x := p.x - (org.x + b.bl + b.pl);
	c := 0;
	if(mc.w + mc.g > 0)
		c = x / (mc.w + mc.g);
	if(x < 0)
		c = 0;
	if(c >= mc.n)
		c = mc.n - 1;
	if(b.st.dirrtl)
		c = mc.n - 1 - c;
	return p.sub(mcoff(mc, c));
}

# b's content painted column by column, each its piece of the flow
paintcolumnsmc(dst: ref Image, b: ref Box, mc: ref Mc, r, clip: Rect, canvasbg: ref Box)
{
	oc := dst.clipr;
	for(c := 0; c < mc.n; c++) {
		cc := clip;
		if(c > 0)
			cc.min.y = max(cc.min.y, r.min.y + mc.starts[0]);
		if(c + 1 < mc.n)
			cc.max.y = min(cc.max.y, r.min.y + mc.starts[0] + mc.starts[c+1] - mc.starts[c]);
		if(!rectok(cc))
			continue;
		dst.clipr = intersect(oc, cc);
		paintcontent1(dst, b, r.addpt(mcoff(mc, c)), cc, canvasbg);
	}
	dst.clipr = oc;
	# the rules between them (Multicol 1 §4)
	st := b.st;
	if(textmask || st.colrulew <= 0 || st.colrules == Style->Bnone || st.colrules == Style->Bhidden || !visible(st.colrulec))
		return;
	x0 := r.min.x + b.bl + b.pl;
	y0 := r.min.y + mc.starts[0];
	for(c = 1; c < mc.n; c++) {
		x := x0 + c * (mc.w + mc.g) - mc.g / 2 - st.colrulew / 2;
		rr := Rect((x, y0), (x + st.colrulew, y0 + mc.colh));
		dst.draw(rr, colorimg(st.colrulec), nil, (0, 0));
	}
}

# ---- state only a layout knows (Overflow 5 �§3; Style->setstate) ----
# By node: Style->Stcurrent for a scroll target that is current in its
# scroll container (its ::scroll-marker and the links of a
# scroll-target-group to it then match :target-current), and for each
# link to one; for a scroller with ::scroll-button()s, the ways it can
# be scrolled (a button its way is :enabled, else :disabled).
Sttarget: adt {
	node:	int;
	x, y, w, h:	int;	# its border box in its scroller's, as if not scrolled
	scroller:	ref Box;
};
sttargets: list of ref Sttarget;
stlinks: list of (int, int);	# a group's link and its scroll-target-group element
stids: list of (string, int);
stseen: array of int;	# by node: a target recorded

scrollstate(root: ref Box, c: ref Style->Computed): array of int
{
	d := curdoc;
	if(root == nil || c == nil || d == nil)
		return nil;
	r := array[d.n] of {* => 0};
	(sttargets, stlinks, stids) = (nil, nil, nil);
	stseen = array[d.n] of {* => 0};
	stwalk(root, nil, 0, 0, 0, c, d, r);
	# the scroll markers' targets: an element with one, current
	# among those of its scroller
	ml: list of ref Sttarget;
	for(l := sttargets; l != nil; l = tl l) {
		t := hd l;
		if(t.node < len c.scrollmarker && c.scrollmarker[t.node] != nil)
			ml = t :: ml;
	}
	stcurrent(ml, r);
	# a scroll-target-group's links: the elements they name, by group
	groups: list of int;
	for(ll := stlinks; ll != nil; ll = tl ll)
		if(!intmember((hd ll).t1, groups))
			groups = (hd ll).t1 :: groups;
	for(; groups != nil; groups = tl groups) {
		g := hd groups;
		gl: list of (int, int);	# link, target
		tl0: list of ref Sttarget;
		for(ll = stlinks; ll != nil; ll = tl ll) {
			(a, ag) := hd ll;
			if(ag != g)
				continue;
			h := d.attr(a, "href");
			id := h[1:];
			tn := 0;
			for(il := stids; il != nil; il = tl il)
				if((hd il).t0 == id) {
					tn = (hd il).t1;
					break;
				}
			if(tn == 0)
				continue;
			gl = (a, tn) :: gl;
			for(l = sttargets; l != nil; l = tl l)
				if((hd l).node == tn) {
					if(!tmember(hd l, tl0))
						tl0 = hd l :: tl0;
					break;
				}
		}
		cur := array[d.n] of {* => 0};
		stcurrent(tl0, cur);
		for(; gl != nil; gl = tl gl)
			if(cur[(hd gl).t1])
				r[(hd gl).t0] |= Style->Stcurrent;
	}
	# a multicol scroller's current column, above the bits: its
	# ::column::scroll-marker's (column-scroll-marker-007)
	for(cl := colgs; cl != nil; cl = tl cl) {
		cg := hd cl;
		if(cg.b.c != c || cg.n >= len r)
			continue;
		mc := mcof(cg.box);
		nc := 0;
		if(mc != nil)
			nc = mc.n;
		r[cg.n] |= (colcur(cg.box, mc, nc) + 1) << 8;
	}
	(sttargets, stlinks, stids, stseen) = (nil, nil, nil, nil);
	return r;
}

intmember(x: int, l: list of int): int
{
	for(; l != nil; l = tl l)
		if(hd l == x)
			return 1;
	return 0;
}

tmember(x: ref Sttarget, l: list of ref Sttarget): int
{
	for(; l != nil; l = tl l)
		if(hd l == x)
			return 1;
	return 0;
}

# b's parent's border box is at (ox, oy) in scroller's, as scrolled;
# group: the scroll-target-group element b is in
stwalk(b, scroller: ref Box, ox, oy, group: int, c: ref Style->Computed, d: ref Dom->Doc, r: array of int)
{
	x := ox + b.x;
	y := oy + b.y;
	n := b.node;
	if(n > 0 && n < d.n && b.st != nil) {
		if(b.st.stgroup)
			group = n;
		nd := d.nodes[n];
		if(group != 0 && nd.tag == Dom->Ta && nd.ns == Dom->HTML) {
			h := d.attr(n, "href");
			if(len h > 1 && h[0] == '#')
				stlinks = (n, group) :: stlinks;
		}
		if(!(stseen[n] & 4)) {
			stseen[n] |= 4;
			if((id := d.attr(n, "id")) != nil)
				stids = (id, n) :: stids;
		}
		if(!(stseen[n] & 1) && b.kind != Kinline && scroller != nil) {
			stseen[n] |= 1;
			(sx, sy) := scrollxy(scroller);
			sttargets = ref Sttarget(n, x - scroller.bl + sx, y - scroller.bt + sy, b.w, b.h, scroller) :: sttargets;
		}	# (an inline box: where its first fragment is, below)
	}
	if(isscroller(b) && b.kind != Kinline) {
		if(n > 0 && n < len c.sbutton && c.sbutton[n] != nil) {
			(sx, sy, cw, ch, sw, sh) := scrollof(b);
			(rx, nil) := scrollrev(b);
			if(sy > 0)
				r[n] |= Style->Stbs;
			if(sy < sh - ch)
				r[n] |= Style->Stbe;
			(lo, hi) := (sx > 0, sx < sw - cw);
			if(rx)
				(lo, hi) = (sx < 0, sx > -(sw - cw));
			if(lo)
				r[n] |= Style->Stis;
			if(hi)
				r[n] |= Style->Stie;
		}
		scroller = b;
		(x, y) = (0, 0);
	}
	# an inline box: where its first fragment is
	if(scroller != nil && b.lines != nil) {
		(sx, sy) := scrollxy(scroller);
		for(i := 0; i < len b.lines; i++) {
			fr := b.lines[i].frags;
			for(j := 0; j < len fr; j++)
				for(k := fr[j].box; k != nil && k != b; k = k.parent)
					if(k.kind == Kinline && k.node > 0 && k.node < len stseen && !(stseen[k.node] & 1)) {
						stseen[k.node] |= 1;
						f := fr[j];
						sttargets = ref Sttarget(k.node, x - scroller.bl + sx + f.x, y - scroller.bt + sy + f.y, f.w, f.h, scroller) :: sttargets;
					}
		}
	}
	for(i := 0; i < len b.kids; i++)
		stwalk(b.kids[i], scroller, x, y, group, c, d, r);
}

scrollxy(b: ref Box): (int, int)
{
	if((s := scrolledof(b)) != nil)
		return (s.x, s.y);
	return (0, 0);
}

# Of each scroller's targets in l, the current one (Overflow 5 �§3.1.8's
# example): along the block axis, then among those tied the inline,
# each target where scrolling it into view would scroll to (its start,
# block; nearest, inline), those near either end spread over the first
# and last eighth of the scrollport; the last at or before where it is
# scrolled to, else the first; of several, the first in tree order
stcurrent(l: list of ref Sttarget, r: array of int)
{
	while(l != nil) {
		sc := (hd l).scroller;
		mine, rest: list of ref Sttarget;
		for(; l != nil; l = tl l)
			if((hd l).scroller == sc)
				mine = hd l :: mine;
			else
				rest = hd l :: rest;
		l = rest;
		(sx, sy, cw, ch, sw, sh) := scrollof(sc);
		a := array[len mine] of ref Sttarget;
		i := 0;
		for(; mine != nil; mine = tl mine)
			a[i++] = hd mine;
		# tree order
		for(i = 1; i < len a; i++)
			for(j := i; j > 0 && a[j].node < a[j-1].node; j--)
				(a[j], a[j-1]) = (a[j-1], a[j]);
		pos := array[len a] of int;
		for(i = 0; i < len a; i++)
			pos[i] = a[i].y;
		a = stpick(a, pos, sy, ch, sh - ch);
		pos = array[len a] of int;
		for(i = 0; i < len a; i++) {
			t := a[i];
			p := sx;	# nearest: where it is, if it is in view
			if(t.x < sx || t.w > cw)
				p = t.x;
			else if(t.x + t.w > sx + cw)
				p = t.x + t.w - cw;
			pos[i] = p;
		}
		a = stpick(a, pos, sx, cw, sw - cw);
		if(len a > 0 && a[0].node < len r)
			r[a[0].node] |= Style->Stcurrent;
	}
}

stpick(a: array of ref Sttarget, pos: array of int, at, size, range: int): array of ref Sttarget
{
	if(len a == 0)
		return a;
	for(i := 0; i < len a; i++) {
		if(pos[i] > range)
			pos[i] = range;
		if(pos[i] < 0)
			pos[i] = 0;
	}
	if(range > 0) {
		dr := size / 8;
		if(dr > range / 2)
			dr = range / 2;
		(lo, hi) := (pos[0], pos[0]);
		for(i = 1; i < len a; i++) {
			if(pos[i] < lo) lo = pos[i];
			if(pos[i] > hi) hi = pos[i];
		}
		for(i = 0; i < len a; i++) {
			if(pos[i] < dr && lo < dr)
				pos[i] = (pos[i] - lo) * dr / (dr - lo);
			else if(pos[i] > range - dr && hi > range - dr)
				pos[i] = range - dr + (pos[i] - (range - dr)) * dr / (hi - (range - dr));
		}
	}
	sel := -1;
	for(i = 0; i < len a; i++)
		if(pos[i] <= at && (sel < 0 || pos[i] > sel))
			sel = pos[i];
	# or one ahead within half a scrollport whose predecessor is more
	# than half a scrollport behind: in view, where the one before is not
	for(i = 0; i < len a; i++)
		if(pos[i] > at && pos[i] < at + size/2) {
			prev := -1;
			for(j := 0; j < len a; j++)
				if(pos[j] < pos[i] && pos[j] > prev)
					prev = pos[j];
			if(prev < at - size/2 && (sel < 0 || sel < at || pos[i] < sel))
				sel = pos[i];
		}
	if(sel < 0) {
		sel = pos[0];
		for(i = 1; i < len a; i++)
			if(pos[i] < sel)
				sel = pos[i];
	}
	n := 0;
	for(i = 0; i < len a; i++)
		if(pos[i] == sel)
			n++;
	b := array[n] of ref Sttarget;
	n = 0;
	for(i = 0; i < len a; i++)
		if(pos[i] == sel)
			b[n++] = a[i];
	return b;
}

# ---- text-fit (Text 4 §9.4) ----
# After its lines are laid, a block with text-fit scales the font of
# each line's text so that the line fills the width it has: grow only
# up, shrink only down, by at most the percentage; consistent by the
# one factor that suits every line with text, per-line each by its own
# but the last, per-line-all every line. The breaks stay where they
# were; along a line the fragments move apart or together as their
# text grows or shrinks (atomic inlines keep their size), a line of
# line-height normal grows with its text and one of a fixed height
# keeps it, the glyphs centred in it; the lines after it move down.
textfit(b: ref Box, h: int): int
{
	st := b.st;
	if(st.fitmode == 0 || len b.lines == 0)
		return h;
	n := len b.lines;
	sc := array[n] of {* => 1.0};
	has := array[n] of {* => 0};
	x0 := b.bl + b.pl;
	for(i := 0; i < n; i++) {
		ln := b.lines[i];
		(tw, ow) := (0.0, 0.0);
		lo := 16r3fffffff;
		hi := -16r3fffffff;
		for(k := 0; k < len ln.frags; k++) {
			f := ln.frags[k];
			if(f.x < lo) lo = f.x;
			if(f.x + f.w > hi) hi = f.x + f.w;
			if(f.kind == Ftext) {
				tw += real f.w - fitfixed(f);	# (a blank between words scales too)
				if(trimws(f.text) != "")
					has[i] = 1;
			}
		}
		if(!has[i])
			continue;
		ow = real (hi - lo) - tw;	# what does not scale
		s := (real (ln.right - x0) - ow) / tw;
		if(st.fitmode == 1 && s < 1.0 || st.fitmode == 2 && s > 1.0)
			s = 1.0;
		if(st.fitlimit > 0.0) {
			if(st.fitmode == 1 && s > st.fitlimit)
				s = st.fitlimit;
			if(st.fitmode == 2 && s < st.fitlimit)
				s = st.fitlimit;
		}
		sc[i] = s;
	}
	case st.fitmethod {
	0 =>
		# consistent: the least, so that no line overflows
		m := -1.0;
		for(i = 0; i < n; i++)
			if(has[i] && (m < 0.0 || sc[i] < m))
				m = sc[i];
		if(m < 0.0)
			return h;
		for(i = 0; i < n; i++)
			sc[i] = m;
	1 =>
		if(n > 1)
			sc[n-1] = 1.0;
	}
	dy := 0;
	for(i = 0; i < n; i++) {
		ln := b.lines[i];
		ln.y += dy;
		for(k := 0; k < len ln.frags; k++) {
			f := ln.frags[k];
			f.y += dy;
			f.base += dy;
			if(f.kind == Fatomic && f.box != nil)
				movebox(f.box, 0, dy);
		}
		ln.base += dy;
		if(sc[i] != 1.0)
			dy += fitline(b, ln, sc[i]);
	}
	return h + dy;
}

# what of a fragment of text's width does not scale with its font:
# letter- and word-spacing given as lengths
fitfixed(f: ref Frag): real
{
	st := f.box.st;
	x := st.lsabs * real len f.text;
	if(st.wsabs != 0.0)
		for(i := 0; i < len f.text; i++)
			if(f.text[i] == ' ')
				x += st.wsabs;
	return x;
}

trimws(s: string): string
{
	for(i := 0; i < len s; i++)
		if(!iswhite(s[i]))
			return s;
	return nil;
}

# the box and its content moved by (dx, dy)
movebox(b: ref Box, dx, dy: int)
{
	b.x += dx;
	b.y += dy;
}

# line ln scaled by s: what its height grew by
fitline(b: ref Box, ln: ref Line, s: real): int
{
	st := b.st;
	# along it: each fragment's start and end moved by the growth of
	# the text before them
	n := len ln.frags;
	ox := array[n] of int;
	ow := array[n] of int;
	g := array[n] of real;
	for(k := 0; k < n; k++) {
		f := ln.frags[k];
		(ox[k], ow[k]) = (f.x, f.w);
		g[k] = 0.0;
		if(f.kind == Ftext)
			g[k] = (real f.w - fitfixed(f)) * (s - 1.0);
	}
	for(k = 0; k < n; k++) {
		f := ln.frags[k];
		a := fitmap(ox, ow, g, ox[k], k, 0);
		e := fitmap(ox, ow, g, ox[k] + ow[k], k, 1);
		if(f.kind == Ftext) {
			f.face = face(fitst(f.box.st, s));
			f.fw += g[k];
			f.x = a;
			f.w = e - a;
		} else if(f.kind == Fatomic) {
			f.x = a;
			if(f.box != nil)
				movebox(f.box, a - ox[k], 0);
		} else {
			f.x = a;
			f.w = e - a;
		}
	}
	# re-align: start, centre or end of what is left over
	lo := 16r3fffffff;
	hi := -16r3fffffff;
	for(k = 0; k < n; k++) {
		f := ln.frags[k];
		if(f.x < lo) lo = f.x;
		if(f.x + f.w > hi) hi = f.x + f.w;
	}
	olo := 16r3fffffff;
	ohi := -16r3fffffff;
	for(k = 0; k < n; k++) {
		if(ox[k] < olo) olo = ox[k];
		if(ox[k] + ow[k] > ohi) ohi = ox[k] + ow[k];
	}
	# in the width the line has (one that overflowed was at its start)
	x0 := b.bl + b.pl;
	free := ln.right - x0 - (hi - lo);
	al := 0;	# 0 where it began, 1 centred, 2 at the end
	case st.align {
	Style->Acenter =>	al = 1;
	Style->Aright =>	al = 2;
	Style->Aend =>
		if(!st.dirrtl)
			al = 2;
	Style->Astart or Style->Ajustify =>
		if(st.dirrtl)
			al = 2;
	}
	if(st.dirrtl && st.align == Style->Aleft)
		al = 0;
	shift := olo - lo;
	if(free < 0 && al != 0)
		shift = x0 - lo;
	else if(al == 1)
		shift = x0 + free/2 - lo;
	else if(al == 2)
		shift = ln.right - hi;
	if(shift != 0)
		for(k = 0; k < n; k++) {
			f := ln.frags[k];
			f.x += shift;
			if(f.kind == Fatomic && f.box != nil)
				movebox(f.box, shift, 0);
		}
	# across it
	fc := face(st);
	(oa, od) := (fc.ascent, fc.descent);
	(na, nd) := (oa * s, od * s);
	oh := ln.h;
	nh := oh;
	if(st.lineheight.kind == Style->Lnormal || st.lineheight.kind == Style->Lnum)
		nh = ir(real oh * s);
	# the baseline: half the leading above the scaled glyphs
	up := na;
	if(turnedlines(b))
		up = nd;	# (vertical-lr's lines are turned over: the descent above)
	nbase := ln.y + ir((real nh - (na + nd)) / 2.0 + up);
	obase := ln.base;
	for(k = 0; k < n; k++) {
		f := ln.frags[k];
		case f.kind {
		Ftext or Fspan =>
			# its box about the baseline, scaled, an inline box's
			# borders and padding not
			(et, eb) := (0, 0);
			if(f.kind == Fspan && f.box != nil)
				(et, eb) = (f.box.bt + f.box.pt, f.box.bb + f.box.pb);
			above := real (obase - f.y - et) * s + real et;
			f.y = nbase - ir(above);
			f.h = ir(real (f.h - et - eb) * s) + et + eb;
			f.base = nbase;
		Fatomic =>
			d := nbase - obase;
			f.y += d;
			f.base += d;
			if(f.box != nil)
				movebox(f.box, 0, d);
		}
	}
	ln.base = nbase;
	ln.h = nh;
	return nh - oh;
}

# where position x of the line moves to: past every fragment of text
# that ends before it by what it grew, into one it is in by a share
fitmap(ox, ow: array of int, g: array of real, x, me, isend: int): int
{
	d := 0.0;
	for(k := 0; k < len ox; k++) {
		if(g[k] == 0.0 || k == me && !isend)
			continue;
		if(k == me || ox[k] + ow[k] <= x)
			d += g[k];
		else if(ox[k] < x && x < ox[k] + ow[k] && ow[k] > 0)
			d += g[k] * real (x - ox[k]) / real ow[k];
	}
	return x + ir(d);
}

fitcache: list of (ref St, real, ref St);

# st with its font scaled by s
fitst(st: ref St, s: real): ref St
{
	for(l := fitcache; l != nil; l = tl l)
		if((hd l).t0 == st && (hd l).t1 == s)
			return (hd l).t2;
	ns := ref *st;
	ns.fontsize *= s;
	ns.letterspacing = ns.lsabs + ns.lspct * ns.fontsize;
	ns.wordspacing = ns.wsabs + ns.wspct * ns.fontsize;
	fitcache = (st, s, ns) :: fitcache;
	return ns;
}
