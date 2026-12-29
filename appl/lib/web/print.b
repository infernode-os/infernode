implement Print;

#
# print - a page of the web on paper: see print.m
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect: import draw;
include "web/dom.m";
	dom: Dom;
	Doc: import dom;
include "web/css.m";
	css: Css;
	Tok, Decl, Rule: import css;
include "web/style.m";
	style: Style;
	St, Len, Paper: import style;
include "outlinefont.m";
include "web/fonts.m";
include "web/layout.m";
	layout: Layout;
include "animimage.m";
include "web/page.m";
	page: Page;
	Pg: import page;
include "web/print.m";

init(pg: Page): string
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	page = pg;
	(css, style, layout) = page->mods();
	dom = load Dom Dom->PATH;
	return nil;
}

# what the @page rules make of a page: its size, the edges of its
# boxes, and its margin boxes
Geom: adt {
	pp:	ref Paper;
	w, h:	real;	# the paper
	mt, mr, mb, ml:	real;	# margins
	x, y, aw, ah:	real;	# the page area
	pr, pb:	real;	# and the padding after it
	name:	string;
	pseudo:	int;
};

# the document laid out for one width of page area
Pass: adt {
	w:	int;
	root:	ref Layout->Box;
	names:	array of string;	# each page's name
};

Maxpass: con 12;

papw, paph, papm: real;

pages(p: ref Pg, w, h, m: real, max: int): list of ref Image
{
	(papw, paph, papm) = (w, h, m);
	(ow, oh, oprint, oew, oeh) := (p.width, p.height, p.env.print, p.env.width, p.env.height);
	r: list of ref Image;
	err := "";
	{
		p.env.print = ir(w - 2.0 * m) << 16 | ir(h - 2.0 * m);
		p.update();	# (its styles for print)
		page->fetchwanted(p);	# (and what only those show)
		r = pages1(p, max);
	} exception e {
	"*" =>
		err = e;
	}
	layout->paged(0, 0, nil);
	(p.env.print, p.env.width, p.env.height) = (oprint, oew, oeh);
	(p.width, p.height) = (ow, oh);
	p.update();
	if(err != "")
		raise err;
	return r;
}

pages1(p: ref Pg, max: int): list of ref Image
{
	# which page has which name follows from the pages' heights, and
	# those from the names
	names := array[] of {""};
	gs: array of ref Geom;
	ps: ref Pass;
	for(i := 0; i < Maxpass; i++) {
		n := len names + 2;	# (two after: a left and a right one)
		ngs := array[n] of ref Geom;
		same := gs != nil && len gs == n;
		for(k := 0; k < n; k++) {
			nm := names[len names - 1];
			if(k < len names)
				nm = names[k];
			ngs[k] = geom(p, nm, k);
			if(same && (gs[k].aw != ngs[k].aw || gs[k].ah != ngs[k].ah || gs[k].name != ngs[k].name))
				same = 0;
		}
		gs = ngs;
		if(same)
			break;
		(p.env.width, p.env.height) = (ir(gs[0].aw), ir(gs[0].ah));
		ps = pass(p, ir(gs[0].aw), gs);
		names = ps.names;
	}
	n := len ps.names;
	if(n > max)
		n = max;
	parts := array[n] of ref Image;
	done := array[n] of {* => 0};
	for(k := 0; k < n; k++) {
		if(done[k])
			continue;
		w := ir(gs[k].aw);
		if(w != ps.w)
			ps = pass(p, w, gs);
		for(i = k; i < n; i++)
			if(ir(gs[i].aw) == w) {
				done[i] = 1;
				parts[i] = area(p, ps, i, gs);
			}
	}
	layout->paged(0, 0, nil);	# (the margin boxes' documents are not pages themselves)
	r: list of ref Image;
	for(k = n - 1; k >= 0; k--)
		if((img := paper(p, gs, k, n, parts[k])) != nil)
			r = img :: r;
	return r;
}

# which page n is: the first is a right one, or a left one where a line
# runs from right to left
pseudo(root: ref St, n: int): int
{
	b := Style->PGright;
	if((n & 1) != (root != nil && root.dirrtl))
		b = Style->PGleft;
	if(n == 0)
		b |= Style->PGfirst;
	return b;
}

pass(p: ref Pg, w: int, gs: array of ref Geom): ref Pass
{
	hs := array[len gs] of int;
	for(i := 0; i < len gs; i++)
		hs[i] = ir(gs[i].ah);
	(p.width, p.height) = (w, hs[0]);
	layout->paged(w, ir(gs[0].aw), hs);
	p.update();
	return ref Pass(w, p.root, layout->pagenames(p.root));
}

rootst(p: ref Pg): ref St
{
	r := p.doc.root();
	if(p.computed == nil || r <= 0 || r >= len p.computed.st)
		return nil;
	return p.computed.st[r];
}

ir(v: real): int
{
	return int v;
}

max2(a, b: real): real
{
	if(a > b)
		return a;
	return b;
}

# the page box (Paged Media 3 §4, §7): each axis' margins, borders,
# padding and area, in px
geom(p: ref Pg, name: string, k: int): ref Geom
{
	root := rootst(p);
	ps := pseudo(root, k);
	# (vw and vh there are of the paper: there is no page area yet)
	(ow, oh) := (p.env.width, p.env.height);
	(p.env.width, p.env.height) = (ir(papw), ir(paph));
	pp := style->paper(p.styles, p.env, root, name, ps, sys->sprint("margin: %gpx", papm));
	(p.env.width, p.env.height) = (ow, oh);
	(w, h) := (papw, paph);
	if(pp.w > 0.0)
		(w, h) = (pp.w, pp.h);
	else if(pp.turn == 1 && w > h || pp.turn == 2 && h > w)
		(w, h) = (h, w);
	st := pp.st;
	(ml, mr, x, aw) := axis(w, st.ml, st.mr, real st.bl, real st.br, st.pl, st.pr, st.width, st.minwidth, st.maxwidth, st.borderbox, 1);
	if(isset(st.width) && !st.ml.isauto() && !st.mr.isauto())
		w = x + aw + real st.br + st.pr.resolve(w) + mr;	# (the box is as large as that makes it: page-size-013)
	(mt, mb, y, ah) := axis(h, st.mt, st.mb, real st.bt, real st.bb, st.pt, st.pb, st.height, st.minheight, st.maxheight, st.borderbox, 1);
	if(isset(st.height) && !st.mt.isauto() && !st.mb.isauto())
		h = y + ah + real st.bb + st.pb.resolve(h) + mb;
	return ref Geom(pp, w, h, mt, mr, mb, ml, x, y, max2(aw, 1.0), max2(ah, 1.0), max2(st.pr.resolve(w), 0.0), max2(st.pb.resolve(h), 0.0), name, ps);
}

axis(size: real, m0, m1: Len, b0, b1: real, p0, p1, w, lo, hi: Len, bbox, keep: int): (real, real, real, real)
{
	(q0, q1) := (max2(p0.resolve(size), 0.0), max2(p1.resolve(size), 0.0));
	(a0, a1) := (m0.isauto(), m1.isauto());
	(v0, v1) := (m0.resolve(size), m1.resolve(size));
	edge := b0 + b1 + q0 + q1;
	aw := size - v0 - v1 - edge;
	fixed_ := 0;
	if(isset(w)) {
		aw = w.resolve(size);
		if(bbox)
			aw -= edge;
		fixed_ = 1;
	}
	if(isset(hi) && aw > (v := hi.resolve(size) - real bbox * edge))
		(aw, fixed_) = (v, 1);
	if(isset(lo) && aw < (v = lo.resolve(size) - real bbox * edge))
		(aw, fixed_) = (v, 1);
	if(aw < 0.0)
		aw = 0.0;
	if(fixed_) {
		rest := size - aw - edge;
		if(a0 && a1)
			v0 = v1 = rest / 2.0;
		else if(a0)
			v0 = rest - v1;
		else if(!keep)
			v1 = rest - v0;
	}
	return (v0, v1, v0 + b0 + q0, aw);
}

# a size that is its content's
kwd(l: Len): int
{
	return l.kind == Style->Lmin || l.kind == Style->Lmax || l.kind == Style->Lfit;
}

isset(l: Len): int
{
	return l.kind == Style->Lpx || l.kind == Style->Lcalc;
}

# the document's part of a page
area(p: ref Pg, ps: ref Pass, c: int, gs: array of ref Geom): ref Image
{
	g := gs[c];
	(w, h) := (ir(g.w), ir(g.h));
	img := layout->canvas(w, h);
	if(img == nil)
		return nil;
	(x, y) := (ir(g.x), ir(g.y));
	ah := ir(g.ah);
	r := Rect((x, y), (x + ps.w, y + ah));
	part := layout->canvas(ps.w, ah);
	if(part == nil)
		return nil;
	p.inframe = 1;
	# the canvas goes on from page to page, and over a page's padding
	# (Paged Media 3 §3.3)
	up := 0;
	for(i := 0; i < c; i++)
		up += ir(gs[i].ah);
	pd := Rect((ir(g.ml) + g.pp.st.bl, ir(g.mt) + g.pp.st.bt), (ir(g.x + g.aw + g.pr), ir(g.y + g.ah + g.pb)));
	if((pd.min.x < r.min.x || pd.min.y < r.min.y || pd.max.x > r.max.x || pd.max.y > r.max.y) && pd.dx() > 0 && pd.dy() > 0 && (all := layout->canvas(pd.dx(), pd.dy())) != nil) {
		at := r.min.sub(pd.min);
		layout->pagepart(2, at.sub((0, up)));
		p.paint(all, layout->pageat(ps.root, c));
		img.draw(pd, all, nil, (0, 0));
	}
	layout->pagepart(1, Point(0, -up));
	p.paint(part, layout->pageat(ps.root, c));
	layout->pagepart(0, Point(0, 0));
	p.inframe = 0;
	img.draw(r, part, nil, (0, 0));
	return img;
}

names := array[] of {
	"top-left-corner", "top-left", "top-center", "top-right", "top-right-corner",
	"right-top", "right-middle", "right-bottom",
	"bottom-right-corner", "bottom-right", "bottom-center", "bottom-left", "bottom-left-corner",
	"left-bottom", "left-middle", "left-top",
};

# page k: its box's background and border, its margin boxes and its
# area, on one picture; turned, if page-orientation says
paper(p: ref Pg, gs: array of ref Geom, k, total: int, part: ref Image): ref Image
{
	g := gs[k];
	(w, h) := (ir(g.w), ir(g.h));
	img := layout->canvas(w, h);
	if(img == nil)
		return nil;
	img.draw(img.r, img.display.white, nil, (0, 0));
	(doc, mb) := markup(p, gs, k, total, nil, 0);
	over: ref Image;
	if(doc != "") {
		any := 0;
		for(i := 0; i < len mb; i++)
			any |= mb[i] != nil && mb[i].on;
		if(any) {
			sizesof(doc, mb, p.url, w, h);
			mb = measured(mb, g);
		}
		(doc, nil) = markup(p, gs, k, total, mb, 0);
		if((under := drawn(doc, p.url, w, h)) != nil)
			img.draw(img.r, under, nil, (0, 0));
		if(any) {
			(doc, nil) = markup(p, gs, k, total, mb, 1);
			over = drawn(doc, p.url, w, h);
		}
	}
	if(part != nil)
		img.draw(img.r, part, nil, (0, 0));
	if(over != nil)
		img.draw(img.r, over, nil, (0, 0));
	case g.pp.orient {
	-1 or 1 =>
		return turned(img, g.pp.orient);
	}
	return img;
}

# ---- the margin boxes (Paged Media 3 §5) ----

Mbox: adt {
	i:	int;	# which of names
	st:	ref St;
	decls:	array of ref Decl;
	on:	int;	# it is generated
	lo, hi:	real;	# its least and greatest content size along its edge
	cr:	real;	# its content's size across it
	x, y, w, h:	real;	# its content box
};

# the page's document: what is under and round its area.  With no
# sizes, one to measure the margin boxes in; whether there are any.
# top: those boxes painted over it, else what is under
markup(p: ref Pg, gs: array of ref Geom, k, total: int, sizes: array of ref Mbox, top: int): (string, array of ref Mbox)
{
	g := gs[k];
	pp := g.pp;
	mb := array[len names] of ref Mbox;
	any := 0;
	for(l := pp.boxes; l != nil; l = tl l) {
		(nm, decls, st) := hd l;
		for(i := 0; i < len names; i++)
			if(names[i] == nm) {
				mb[i] = ref Mbox(i, st, decls, generated(decls), 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
				any |= mb[i].on;
			}
	}
	under := "";
	edge := "";
	own := "";
	bbox := 0;	# its background-origin is its border box
	for(i := 0; i < len pp.decls; i++) {
		d := pp.decls[i];
		t := d.name + ":" + css->tostring(d.val) + ";";
		if(prefix(d.name, "background")) {
			under += t;
			if(d.name == "background-origin") {
				v := nows(d.val);
				bbox = len v > 0 && v[0].kind == Css->Kident && v[0].s == "border-box";
			}
		}
		else if(prefix(d.name, "border") || prefix(d.name, "outline") || d.name == "box-shadow")
			edge += t;
		else if(passed(d.name))
			own += t;
	}
	if(!any && under == "" && edge == "")
		return ("", nil);
	s := "<!DOCTYPE html><style>" + faces(p) + "html,body{margin:0;background:none}.c{height:0}.m{position:absolute;display:flex!important;flex-direction:column;text-align:center}";
	html := "";
	if(sizes == nil) {
		for(i = 0; i < len mb; i++)
			if(mb[i] != nil && mb[i].on) {
				(d, c) := boxdecls(mb[i]);
				s += sys->sprint(".b%d{%s%s}.b%d::before{%s}", i, aligns(i), d, i, c);
				if(i % 4 != 0 || kwd(mb[i].st.width) || kwd(mb[i].st.height)) {	# (a corner's is its corner's)
					vm := mb[i].st.wmode != Style->WMhtb;
					w := "max-content";
					h := "auto";
					if((side(i) & 1) && i % 4 != 0) {
						(nil, nil, nil, cw) := across(mb[i], g);
						w = sys->sprint("%gpx", cw);
						if(vm)
							h = "max-content";
					} else if(vm) {
						(nil, nil, nil, ch) := across(mb[i], g);
						h = sys->sprint("%gpx", ch);
					}
					html += sys->sprint("<div id=x%d class=\"m b%d\" style=\"width:%s!important;height:%s!important;min-height:0!important;max-height:none!important;min-width:0!important;max-width:none!important;border:0!important;padding:0!important;margin:0!important\"></div>", i, i, w, h);
					if((side(i) & 1) && vm)
						html += sys->sprint("<div id=n%d class=\"m b%d\" style=\"width:%s!important;height:min-content!important;min-height:0!important;max-height:none!important;border:0!important;padding:0!important;margin:0!important\"></div>", i, i, w);
					if(!(side(i) & 1) && !vm)
						html += sys->sprint("<div id=n%d class=\"m b%d\" style=\"width:min-content!important;height:auto!important;min-width:0!important;max-width:none!important;border:0!important;padding:0!important;margin:0!important\"></div>", i, i);
				}
			}
		return (s + "</style>" + counted(p, gs, k, total, own, html), mb);
	}
	if(under != "" && !top) {
		# over the whole paper, placed in the page's box
		# (page-background-005): what is round that a border here
		st := pp.st;
		(b0, b1, b2, b3) := (g.mt, g.mr, g.mb, g.ml);
		(p0, p1, p2, p3) := (g.y - b0, g.w - b1 - g.x - g.aw, g.h - b2 - g.y - g.ah, g.x - b3);
		if(bbox)
			under += "background-origin:padding-box;";
		else {
			(b0, b1, b2, b3) = (b0 + real st.bt, b1 + real st.br, b2 + real st.bb, b3 + real st.bl);
			(p0, p1, p2, p3) = (p0 - real st.bt, p1 - real st.br, p2 - real st.bb, p3 - real st.bl);
		}
		html += sys->sprint("<div style=\"position:absolute;box-sizing:border-box;left:0;top:0;width:%gpx;height:%gpx;border:solid transparent;border-width:%gpx %gpx %gpx %gpx;padding:%gpx %gpx %gpx %gpx;%sbackground-clip:border-box\"></div>",
			g.w, g.h, max2(b0, 0.0), max2(b1, 0.0), max2(b2, 0.0), max2(b3, 0.0), max2(p0, 0.0), max2(p1, 0.0), max2(p2, 0.0), max2(p3, 0.0), attr(under));
	}
	if(edge != "" && !top)
		html += sys->sprint("<div style=\"position:absolute;box-sizing:border-box;left:%gpx;top:%gpx;width:%gpx;height:%gpx;%s\"></div>", g.ml, g.mt, g.x + g.aw + g.pr + real g.pp.st.br - g.ml, g.y + g.ah + g.pb + real g.pp.st.bb - g.mt, attr(edge));
	for(i = 0; i < len sizes; i++) {
		b := sizes[i];
		if(b == nil || !b.on || top != (b.st.zauto || b.st.z >= 0))
			continue;
		(d, c) := boxdecls(b);
		s += sys->sprint(".b%d{%s%s}.b%d::before{%s}", i, aligns(i), d, i, c);
		# (what one counts is for it alone)
		html += sys->sprint("<div><div class=\"m b%d\" style=\"box-sizing:content-box!important;margin:0!important;min-width:0!important;min-height:0!important;max-width:none!important;max-height:none!important;left:%gpx!important;top:%gpx!important;right:auto!important;bottom:auto!important;width:%gpx!important;height:%gpx!important\"></div>%s</div>",
			i, b.x - real b.st.bl - max2(b.st.pl.resolve(g.w), 0.0), b.y - real b.st.bt - max2(b.st.pt.resolve(g.h), 0.0), b.w, b.h, uncount(b.decls));
	}
	return (s + "</style>" + counted(p, gs, k, total, own, html), nil);
}

# the document's web fonts
faces(p: ref Pg): string
{
	s := "";
	for(l := p.styles.sheets; l != nil; l = tl l)
		s = facesin((hd l).t0.rules, (hd l).t2) + s;
	return s;
}

facesin(r: array of ref Rule, base: string): string
{
	s := "";
	for(i := 0; i < len r; i++)
		pick x := r[i] {
		Fontface =>
			s += "@font-face{";
			for(j := 0; j < len x.decls; j++)
				s += x.decls[j].name + ":" + css->tostring(style->absurl(x.decls[j].val, base)) + ";";
			s += "}";
		Media =>
			s += facesin(x.rules, base);
		Supports =>
			s += facesin(x.rules, base);
		Layer =>
			s += facesin(x.rules, base);
		}
	return s;
}

# html in page k, the pages before it there for what they count
counted(p: ref Pg, gs: array of ref Geom, k, total: int, own, html: string): string
{
	s := "";
	st := rootst(p);
	reset := sys->sprint("page 0 pages %d", total);
	root := "";
	if(st != nil && st.counterreset != nil)
		for(i := 0; i < len st.counterreset; i++)	# (kept without its blanks)
			root += " " + css->tostring(st.counterreset[i:i+1]);
	reset += " " + strip(root, "pages");
	s = "<body style=\"counter-reset:" + attr(reset) + "\">";
	for(j := 0; j <= k; j++) {
		incr := "";
		c := "";
		for(i := 0; i < len gs[j].pp.decls; i++) {
			d := gs[j].pp.decls[i];
			case d.name {
			"counter-increment" =>
				incr = strip(strip(css->tostring(d.val), "pages"), "none");
			"counter-reset" or "counter-set" =>
				c += d.name + ":" + strip(css->tostring(d.val), "pages") + ";";
			}
		}
		(nil, w) := sys->tokenize(incr, " ");
		for(; w != nil && hd w != "page"; w = tl w)
			;
		if(w == nil)
			incr = "page 1 " + incr;
		c += "counter-increment:" + incr + ";";
		if(j == k)
			s += "<div style=\"" + attr(own + c) + "\">" + html + "</div>";
		else
			s += "<div class=c style=\"" + attr(c) + "\"></div>";
	}
	return s;
}

# a list of counters without one, and its number
strip(s, nm: string): string
{
	(nil, l) := sys->tokenize(s, " \t\n");
	r := "";
	for(; l != nil; l = tl l) {
		if(hd l == nm) {
			if(tl l != nil && ((hd tl l)[0] >= '0' && (hd tl l)[0] <= '9' || (hd tl l)[0] == '-'))
				l = tl l;
			continue;
		}
		if(r != "")
			r += " ";
		r += hd l;
	}
	return r;
}

# a margin box's declarations, and those of what is in it
boxdecls(b: ref Mbox): (string, string)
{
	(s, c) := ("", "");
	for(i := 0; i < len b.decls; i++) {
		d := b.decls[i];
		t := d.name + ":" + css->tostring(d.val) + ";";
		case d.name {
		"content" =>
			c += "content:" + css->tostring(onelevel(d.val)) + ";";
		"display" or "position" or "float" or "clear" or "left" or "top" or "right" or "bottom" or "flex-direction" or "page" or "size" or
		"columns" or "rotate" or "scale" or "translate" or "transform" or "orphans" or "widows" =>
			;	# (nothing to a margin box: §7.2)
		"vertical-align" =>
			case css->tostring(d.val) {
			"top" =>	s += "justify-content:flex-start;";
			"middle" =>	s += "justify-content:center;";
			"bottom" =>	s += "justify-content:flex-end;";
			}
		"counter-reset" or "counter-increment" or "counter-set" =>
			if((v := strip(css->tostring(d.val), "pages")) != "")
				s += d.name + ":" + v + ";";
		* =>
			if(!prefix(d.name, "column-") && !prefix(d.name, "inset"))
				s += t;
		}
	}
	return (s, c);
}

# takes back what a margin box adds to its page's counters
uncount(decls: array of ref Decl): string
{
	incr := "";
	reset := "";
	for(i := 0; i < len decls; i++)
		case decls[i].name {
		"counter-increment" =>	incr = strip(css->tostring(decls[i].val), "pages");
		"counter-reset" =>	reset = css->tostring(decls[i].val);
		}
	(nil, rl) := sys->tokenize(reset, " \t\n");
	r := "";
	(nil, l) := sys->tokenize(incr, " \t\n");
	while(l != nil) {
		nm := hd l;
		l = tl l;
		n := 1;
		if(l != nil && ((hd l)[0] >= '0' && (hd l)[0] <= '9' || (hd l)[0] == '-' || (hd l)[0] == '+')) {
			n = int hd l;
			l = tl l;
		}
		for(q := rl; q != nil && hd q != nm; q = tl q)
			;
		if(q == nil && nm != "none")
			r += sys->sprint(" %s %d", nm, -n);
	}
	if(r == "")
		return "";
	return "<div class=c style=\"counter-increment:" + attr(r) + "\"></div>";
}

# a page's counters are one level, whatever resets them: counters() is
# the innermost alone, counter()
onelevel(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		r[i] = v[i];
		if(v[i].kind != Css->Kfunction || v[i].s != "counters")
			continue;
		k := v[i].kids;
		a, b: int;	# the separator's commas
		for(a = 0; a < len k && k[a].kind != Css->Kcomma; a++)
			;
		for(b = a + 1; b < len k && k[b].kind != Css->Kcomma; b++)
			;
		t := array[a] of ref Tok;
		t[0:] = k[0:a];
		if(b < len k) {
			t = array[a + len k - b] of ref Tok;
			t[0:] = k[0:a];
			t[a:] = k[b:];
		}
		r[i] = ref *v[i];
		r[i].s = "counter";
		r[i].kids = t;
	}
	return r;
}

# where a margin box's content is until it says (Paged Media 3 §5.4)
aligns(i: int): string
{
	a := "center";
	v := "center";
	case names[i] {
	"top-left" or "bottom-left" or "top-right-corner" or "bottom-right-corner" =>	a = "left";
	"top-right" or "bottom-right" or "top-left-corner" or "bottom-left-corner" =>	a = "right";
	"left-top" or "right-top" =>	v = "flex-start";
	"left-bottom" or "right-bottom" =>	v = "flex-end";
	}
	return "text-align:" + a + ";justify-content:" + v + ";";
}

generated(d: array of ref Decl): int
{
	on := 0;
	for(i := 0; i < len d; i++)
		if(d[i].name == "content") {
			v := css->tostring(d[i].val);
			on = v != "none" && v != "normal" && v != "initial" && v != "inherit";
		}
	return on;
}

# what a page's own declarations pass to its margin boxes
passed(nm: string): int
{
	return prefix(nm, "font") || prefix(nm, "text-") && nm != "text-overflow" || prefix(nm, "--") || prefix(nm, "word-") || nm == "color" ||
		nm == "line-height" || nm == "letter-spacing" || nm == "white-space" || nm == "direction" || nm == "visibility" || nm == "quotes";
}

# the edge a margin box is on: 0 the top, 1 the right, 2 the bottom, 3
# the left; a corner's the one it begins
nows(v: array of ref Tok): array of ref Tok
{
	n := 0;
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++)
		if(v[i].kind != Css->Kws)
			r[n++] = v[i];
	return r[0:n];
}

side(i: int): int
{
	return i / 4;
}

# across its edge (its height at the top): where its content begins,
# from the margin area's edge, its margins and what is left for it
across(b: ref Mbox, g: ref Geom): (real, real, real, real)
{
	case side(b.i) {
	0 =>	return cross(b.st, g.mt, 0, 0);
	1 =>	return cross(b.st, g.mr, 1, 1);
	2 =>	return cross(b.st, g.mb, 0, 1);
	}
	return cross(b.st, g.ml, 1, 0);
}

# over-constrained, the margin at the paper's edge gives way: outer 0,
# the first
cross(st: ref St, size: real, horiz, outer: int): (real, real, real, real)
{
	m0, m1: Len;
	v0, v1, x, w: real;
	if(horiz) {
		(m0, m1) = (st.ml, st.mr);
		(v0, v1, x, w) = axis(size, st.ml, st.mr, real st.bl, real st.br, st.pl, st.pr, st.width, st.minwidth, st.maxwidth, st.borderbox, 0);
	} else {
		(m0, m1) = (st.mt, st.mb);
		(v0, v1, x, w) = axis(size, st.mt, st.mb, real st.bt, real st.bb, st.pt, st.pb, st.height, st.minheight, st.maxheight, st.borderbox, 0);
	}
	# an auto margin is no less than nothing, and what is then too much
	# is over-constrained
	give := 0;
	if(m0.isauto() && v0 < 0.0 || m1.isauto() && v1 < 0.0)
		give = 1;
	if(give || !m0.isauto() && !m1.isauto()) {
		all := v0 + v1;
		(u0, u1) := (0.0, 0.0);
		if(!m0.isauto())
			u0 = m0.resolve(size);
		if(!m1.isauto())
			u1 = m1.resolve(size);
		if(outer == 0)
			u0 = all - u1;
		else
			u1 = all - u0;
		x += u0 - v0;
		(v0, v1) = (u0, u1);
	}
	return (v0, v1, x, w);
}

# the margin boxes placed, by what they measure in s
measured(mb: array of ref Mbox, g: ref Geom): array of ref Mbox
{
	for(i := 0; i < len mb; i++) {
		b := mb[i];
		if(b == nil || !b.on)
			continue;
		if(i % 4 == 0 && (kwd(b.st.width) || kwd(b.st.height))) {
			st := ref *b.st;
			if(kwd(st.width))
				st.width = Style->Len(Style->Lpx, b.hi, 0.0, nil);
			if(kwd(st.height))
				st.height = Style->Len(Style->Lpx, b.cr, 0.0, nil);
			st.borderbox = 0;
			b.st = st;
		}
		if(i % 4 != 0) {
			# a size that is its content's
			l := b.st.height;
			if(side(i) & 1)
				l = b.st.width;
			if(kwd(l)) {
				st := ref *b.st;
				v := Style->Len(Style->Lpx, b.cr, 0.0, nil);
				if(side(i) & 1)
					st.width = v;
				else
					st.height = v;
				st.borderbox = 0;
				b.st = st;
			}
		}
		(nil, nil, c, cw) := across(b, g);
		case side(i) {
		0 =>	(b.y, b.h) = (c, cw);
		1 =>	(b.x, b.w) = (g.w - g.mr + c, cw);
		2 =>	(b.y, b.h) = (g.h - g.mb + c, cw);
		3 =>	(b.x, b.w) = (c, cw);
		}
		if(i % 4 == 0) {	# a corner
			case i {
			0 =>	(nil, nil, b.x, b.w) = cross(b.st, g.ml, 1, 0);
			4 =>	(nil, nil, b.y, b.h) = cross(b.st, g.mt, 0, 0);
			8 =>	(nil, nil, b.x, b.w) = cross(b.st, g.mr, 1, 1); b.x += g.w - g.mr;
			12 =>	(nil, nil, b.y, b.h) = cross(b.st, g.mb, 0, 1); b.y += g.h - g.mb;
			}
		}
	}
	along(mb, 1, 2, 3, g.ml, g.w - g.ml - g.mr, 1);
	along(mb, 5, 6, 7, g.mt, g.h - g.mt - g.mb, 0);
	along(mb, 11, 10, 9, g.ml, g.w - g.ml - g.mr, 1);
	along(mb, 15, 14, 13, g.mt, g.h - g.mt - g.mb, 0);
	return mb;
}

# the three boxes along an edge, size long from at (§5.3.2): what they
# are given, the middle one at the middle
along(mb: array of ref Mbox, ia, ib, ic: int, at, size: real, horiz: int)
{
	x := array[3] of ref Mbox;
	ix := array[] of {ia, ib, ic};
	for(i := 0; i < 3; i++)
		if(mb[ix[i]] != nil && mb[ix[i]].on)
			x[i] = mb[ix[i]];
	used := share(x, size, horiz, array[3] of {* => -1.0});
	# held to its max-, then its min-
	fix := array[3] of {* => -1.0};
	for(pass_ := 0; pass_ < 2; pass_++) {
		again := 0;
		for(i = 0; i < 3; i++)
			if(x[i] != nil) {
				st := x[i].st;
				(l, w) := (st.maxheight, st.width);
				if(horiz)
					l = st.maxwidth;
				if(pass_) {
					l = st.minheight;
					if(horiz)
						l = st.minwidth;
				}
				if(!isset(l))
					continue;
				v := l.resolve(size) + edges(st, size, horiz);
				if(st.borderbox)
					v -= edges(st, size, horiz) - margins(st, size, horiz);
				if(pass_ == 0 && used[i] > v || pass_ == 1 && used[i] < v)
					(fix[i], again) = (v, 1);
				w = w;
			}
		if(again)
			used = share(x, size, horiz, fix);
	}
	for(i = 0; i < 3; i++) {
		if((b := x[i]) == nil)
			continue;
		p := at;
		if(i == 1)
			p = at + (size - used[1]) / 2.0;
		else if(i == 2)
			p = at + size - used[2];
		(m, bd, pd) := (b.st.mt, b.st.bt, b.st.pt);
		if(horiz)
			(m, bd, pd) = (b.st.ml, b.st.bl, b.st.pl);
		p += m.resolve(size) + real bd + pd.resolve(size);
		w := max2(used[i] - edges(b.st, size, horiz), 0.0);
		if(horiz)
			(b.x, b.w) = (p, w);
		else
			(b.y, b.h) = (p, w);
	}
}

margins(st: ref St, size: real, horiz: int): real
{
	if(horiz)
		return st.ml.resolve(size) + st.mr.resolve(size);
	return st.mt.resolve(size) + st.mb.resolve(size);
}

edges(st: ref St, size: real, horiz: int): real
{
	m := margins(st, size, horiz);
	if(horiz)
		return m + real (st.bl + st.br) + st.pl.resolve(size) + st.pr.resolve(size);
	return m + real (st.bt + st.bb) + st.pt.resolve(size) + st.pb.resolve(size);
}

# the outer sizes
share(x: array of ref Mbox, size: real, horiz: int, fix: array of real): array of real
{
	set := array[3] of {* => -1.0};
	lo := array[3] of {* => 0.0};
	hi := array[3] of {* => 0.0};
	for(i := 0; i < 3; i++) {
		if(x[i] == nil) {
			set[i] = 0.0;
			continue;
		}
		st := x[i].st;
		l := st.height;
		if(horiz)
			l = st.width;
		e := edges(st, size, horiz);
		if(fix[i] >= 0.0)
			set[i] = fix[i];
		else if(isset(l)) {
			set[i] = l.resolve(size) + e;
			if(st.borderbox)
				set[i] -= e - margins(st, size, horiz);
		}
		(lo[i], hi[i]) = (x[i].lo + e, x[i].hi + e);
		if(set[i] >= 0.0)
			lo[i] = hi[i] = set[i];
	}
	r := array[3] of real;
	if(x[1] == nil) {
		(r[0], r[2]) = two(set[0], lo[0], hi[0], set[2], lo[2], hi[2], size);
		r[1] = 0.0;
		return r;
	}
	# the middle one beside twice the greater of the others
	if(set[1] >= 0.0)
		r[1] = set[1];
	else {
		# each of them tried, and the one that leaves it the less
		# taken (dimensions-007)
		r[1] = size;
		for(i = 0; i < 3; i += 2) {
			(l1, h1, l2, h2) := (lo[1], hi[1], 2.0 * lo[i], 2.0 * hi[i]);
			s2 := -1.0;
			if(set[i] >= 0.0)
				s2 = 2.0 * set[i];
			else if(h1 <= 0.0 && h2 <= 0.0)
				(l1, h1, l2, h2) = (0.001, 0.001, 0.002, 0.002);	# (all alike: a third each)
			(v, nil) := two(-1.0, l1, h1, s2, l2, h2, size);
			if(v < r[1])
				r[1] = v;
		}
		r[1] = max2(r[1], 0.0);
	}
	rest := (size - r[1]) / 2.0;
	for(i = 0; i < 3; i += 2)
		if(set[i] >= 0.0)
			r[i] = set[i];
		else
			r[i] = rest;
	return r;
}

# size shared by two boxes: each its greatest and the rest by those, or
# between its least and that, or its least and the want by those
two(sa, la, ha, sb, lb, hb, size: real): (real, real)
{
	if(sa >= 0.0 && sb >= 0.0)
		return (sa, sb);
	if(sa >= 0.0)
		return (sa, size - sa);
	if(sb >= 0.0)
		return (size - sb, sb);
	(ba, bb, fa, fb) := (ha, hb, ha, hb);
	if(ha + hb > size)
		if(la + lb <= size)
			(ba, bb, fa, fb) = (la, lb, ha - la, hb - lb);
		else
			(ba, bb, fa, fb) = (la, lb, la, lb);
	if(fa + fb <= 0.0)
		(fa, fb) = (1.0, 1.0);
	d := size - ba - bb;
	return (ba + d * fa / (fa + fb), bb + d * fb / (fa + fb));
}

# ---- drawing ----

ctype: con "text/html;charset=utf-8";

# each margin box's least and greatest sizes along its edge, from the
# document made to measure them in
sizesof(s: string, mb: array of ref Mbox, url: string, w, h: int)
{
	q := page->parse(array of byte s, ctype, url, w, h);
	if(q == nil)
		return;
	for(i := 0; i < len mb; i++) {
		if(mb[i] == nil || !mb[i].on || i % 4 == 0 && !kwd(mb[i].st.width) && !kwd(mb[i].st.height))
			continue;
		(xw, xh) := boxof(q, sys->sprint("x%d", i));
		(nw, nh) := (xw, xh);
		if((side(i) & 1) == (mb[i].st.wmode != Style->WMhtb))
			(nw, nh) = boxof(q, sys->sprint("n%d", i));
		if((side(i) & 1) && i % 4 != 0)
			(mb[i].lo, mb[i].hi, mb[i].cr) = (nh, xh, xw);
		else
			(mb[i].lo, mb[i].hi, mb[i].cr) = (nw, xw, xh);
	}
	q.close();
}

boxof(q: ref Pg, id: string): (real, real)
{
	for(n := 1; n < q.doc.n; n++)
		if(q.doc.nodes[n] != nil && q.doc.attr(n, "id") == id) {
			l := layout->boxes(q.root, n);
			if(l != nil)
				return (real (hd l).w, real (hd l).h);
		}
	return (0.0, 0.0);
}

drawn(s, url: string, w, h: int): ref Image
{
	q := page->parse(array of byte s, ctype, url, w, h);
	if(q == nil)
		return nil;
	img := layout->canvas(w, h);
	if(img != nil) {
		q.inframe = 1;
		q.paint(img, Point(0, 0));
	}
	q.close();
	return img;
}

# a page turned a quarter: way 1 clockwise, -1 the other
turned(img: ref Image, way: int): ref Image
{
	(w, h) := (img.r.dx(), img.r.dy());
	out := layout->canvas(h, w);
	if(out == nil)
		return img;
	src := array[w * h * 4] of byte;
	if(img.readpixels(img.r, src) < 0)
		return img;
	dst := array[w * h * 4] of byte;
	for(y := 0; y < h; y++)
		for(x := 0; x < w; x++) {
			(tx, ty) := (h - 1 - y, x);
			if(way < 0)
				(tx, ty) = (y, w - 1 - x);
			a := (y * w + x) * 4;
			b := (ty * h + tx) * 4;
			dst[b:] = src[a:a+4];
		}
	out.writepixels(out.r, dst);
	return out;
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

attr(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'"' =>	r += "&quot;";
		'&' =>	r += "&amp;";
		'<' =>	r += "&lt;";
		* =>	r[len r] = s[i];
		}
	return r;
}
