implement Docengine;

#
# pdfdoc - PDF documents for Xenith's document view (docengine(2)).
#
# A sheet a page, its size at scale 100 the page's in points, so a
# page is painted at 72 * scale/100 dots to the inch: sharp at any
# zoom. pdf(2), the interpreter, is loaded with the first document;
# each document is its own Doc, so windows page on their own.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect: import draw;

include "pdf.m";
	pdf: PDF;
	Doc: import pdf;

include "docengine.m";

MAXREAD: con 64*1024*1024;

State: adt {
	doc:	ref Doc;
	sizes:	array of Point;
	texts:	array of string;	# each page's text
	runs:	array of array of Run;	# the pages' words, kept for the last NRUNS asked for
	ranked:	list of int;	# those pages, latest first
	links:	array of array of Link;	# each page's, once asked for
};

NRUNS: con 32;

display: ref Display;
docs: array of ref State;
# a document's opener runs on a proc of its own (sheetview), beside
# another's and the closes Xenith makes: two at once took one slot,
# one document lost and two windows sharing the other
docslock: chan of int;

init(d: ref Display): string
{
	if(docslock == nil)
		docslock = chan[1] of int;
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	display = d;
	return nil;
}

# loaded once: two documents opening at once each loaded it, and
# the one loaded first lost its documents to the other
loadpdf(): string
{
	docslock <-= 1;
	err := loadpdf0();
	<-docslock;
	return err;
}

loadpdf0(): string
{
	if(pdf != nil)
		return nil;
	p := load PDF PDF->PATH;
	if(p == nil)
		return sys->sprint("cannot load %s: %r", PDF->PATH);
	if((err := p->init(display)) != nil)
		return "pdf: " + err;
	pdf = p;
	return nil;
}

open(data: array of byte, name: string, nil: ref Style): (int, string)
{
	if((err := loadpdf()) != nil)
		return (-1, err);
	if(data == nil && (data = readfile(name)) == nil)
		return (-1, sys->sprint("cannot read %s: %r", name));
	doc: ref Doc;
	{
		(doc, err) = pdf->open(data, nil);
	} exception e {
	"*" =>
		return (-1, "PDF: " + e);
	}
	if(doc == nil)
		return (-1, "PDF: " + err);
	n := doc.pagecount();
	if(n <= 0)
		return (-1, "PDF: no pages");
	sizes := array[n] of Point;
	for(i := 0; i < n; i++){
		(w, h) := doc.pagesize(i+1);
		if(w <= 0.0 || h <= 0.0)
			(w, h) = (612.0, 792.0);
		sizes[i] = Point(int w, int h);	# int of a real rounds
	}
	return (add(ref State(doc, sizes, array[n] of string, array[n] of array of Run, nil, array[n] of array of Link)), nil);
}

close(h: int)
{
	if((s := get(h)) != nil)
		s.doc.close();
	docslock <-= 1;
	if(h >= 0 && h < len docs)
		docs[h] = nil;
	<-docslock;
}

nsheets(h: int): int
{
	if((s := get(h)) == nil)
		return 0;
	return len s.sizes;
}

sheetsize(h: int, n: int): Point
{
	s := get(h);
	if(s == nil || n < 0 || n >= len s.sizes)
		return Point(0, 0);
	return s.sizes[n];
}

restyle(nil: int, nil: ref Style): string
{
	return nil;
}

scalable(nil: int): int
{
	return 1;
}

pinned(nil: int): int
{
	return 0;
}

paint(h: int, n: int, scale: int, dst: ref Image, r: Rect, org: Point): string
{
	s := get(h);
	if(s == nil || n < 0 || n >= len s.sizes)
		return "no such page";
	im: ref Image;
	err: string;
	{
		if(r.eq(dst.r) && org.eq((0, 0))){
			# the whole page onto an image of its own: drawn there
			if((err = s.doc.paint(n+1, real scale / 100.0, dst)) != nil && !prefix("render warning", err))
				return "render: " + err;
			return nil;
		}
		dpi := (72 * scale + 50) / 100;
		if(dpi < 1)
			dpi = 1;
		(im, err) = s.doc.renderpage(n+1, dpi);
	} exception e {
	"*" =>
		return "render: " + e;
	}
	if(im == nil)
		return "render: " + err;
	dst.draw(r, im, nil, im.r.min.add(org));
	return nil;
}

# The document's text: its pages', each extracted once and kept (a
# search reads them), joined
text(h: int): string
{
	s := get(h);
	if(s == nil)
		return nil;
	parts := array[len s.sizes] of array of byte;
	total := 0;
	for(n := 0; n < len s.sizes; n++){
		t := sheettext(h, n);
		if(n > 0)
			t = "\n\n--- Page " + string (n+1) + " ---\n\n" + t;
		parts[n] = array of byte t;
		total += len parts[n];
	}
	b := array[total] of byte;
	o := 0;
	for(n = 0; n < len parts; n++){
		b[o:] = parts[n];
		o += len parts[n];
	}
	return string b;
}

sheettext(h: int, n: int): string
{
	s := get(h);
	if(s == nil || n < 0 || n >= len s.sizes)
		return nil;
	if(s.texts[n] == nil){
		{
			s.texts[n] = s.doc.extracttext(n+1);
		} exception {
		"*" =>
			s.texts[n] = "";
		}
	}
	return s.texts[n];
}

# The words on a page and where they are drawn (pdf(2) follows the
# page's text state as it renders it)
runs(h: int, n: int): array of Run
{
	s := get(h);
	if(s == nil || n < 0 || n >= len s.sizes)
		return nil;
	if(s.runs[n] == nil){
		l: list of (string, Rect);
		{
			l = s.doc.words(n+1);
		} exception {
		"*" =>
			l = nil;
		}
		k := 0;
		for(t := l; t != nil; t = tl t)
			k++;
		a := array[k] of Run;
		for(i := 0; l != nil; l = tl l){
			(w, r) := hd l;
			a[i++] = Run(w, r);
		}
		s.runs[n] = a;
		# a few pages' words kept: a document's are many
		keep: list of int;
		nk := 1;
		for(rl := s.ranked; rl != nil; rl = tl rl)
			if(nk < NRUNS){
				keep = hd rl :: keep;
				nk++;
			} else
				s.runs[hd rl] = nil;
		s.ranked = nil;
		for(; keep != nil; keep = tl keep)
			s.ranked = hd keep :: s.ranked;
		s.ranked = n :: s.ranked;
	}
	return s.runs[n];
}

# The document's links: a URI, or "#page=N" for one of its pages
source(nil: int, nil: int, nil: Point): (ref Run, int, int)
{
	return (nil, -1, -1);
}

placed(nil: int, nil: int): (int, ref Run, int, int)
{
	return (-1, nil, -1, -1);
}

find(nil, nil: int, nil: string): (int, array of Rect)
{
	return (0, nil);
}

links(h: int): array of Link
{
	s := get(h);
	if(s == nil)
		return nil;
	l: list of Link;
	k := 0;
	for(n := len s.sizes - 1; n >= 0; n--){
		a := pagelinks(s, n);
		for(i := len a - 1; i >= 0; i--){
			l = a[i] :: l;
			k++;
		}
	}
	r := array[k] of Link;
	for(i := 0; l != nil; l = tl l)
		r[i++] = hd l;
	return r;
}

# The link at p on page n; the last drawn if they overlap
linkat(h: int, n: int, p: Point): string
{
	s := get(h);
	if(s == nil || n < 0 || n >= len s.sizes)
		return nil;
	a := pagelinks(s, n);
	for(i := len a - 1; i >= 0; i--)
		if(p.in(a[i].r))
			return a[i].url;
	return nil;
}

pagelinks(s: ref State, n: int): array of Link
{
	if(s.links[n] == nil){
		l: list of (Rect, string);
		{
			l = s.doc.links(n+1);
		} exception {
		"*" =>
			l = nil;
		}
		k := 0;
		for(t := l; t != nil; t = tl t)
			k++;
		a := array[k] of Link;
		for(i := 0; l != nil; l = tl l){
			(r, u) := hd l;
			a[i++] = Link(n, r, u);
		}
		s.links[n] = a;
	}
	return s.links[n];
}

lineto(nil: int, nil: int): (int, int)
{
	return (0, 0);
}

lineat(nil: int, nil: int, nil: int): int
{
	return 0;
}

viewing(nil: int, nil: int, nil: int)
{
}

commands(nil: int): list of string
{
	return nil;
}

command(nil: int, cmd, nil: string): string
{
	return "unknown command " + cmd;
}

events(nil: int): chan of string
{
	return nil;
}

name(nil: int): string
{
	return nil;
}

click(nil: int, nil: int, nil: Point): string
{
	return nil;
}

key(nil: int, nil: int): string
{
	return nil;
}

files(nil: int): string
{
	return nil;
}

add(s: ref State): int
{
	docslock <-= 1;
	h := add0(s);
	<-docslock;
	return h;
}

add0(s: ref State): int
{
	for(i := 0; i < len docs; i++)
		if(docs[i] == nil){
			docs[i] = s;
			return i;
		}
	n := array[len docs + 4] of ref State;
	n[0:] = docs;
	n[len docs] = s;
	h := len docs;
	docs = n;
	return h;
}

get(h: int): ref State
{
	d := docs;
	if(h < 0 || h >= len d)
		return nil;
	return d[h];
}

readfile(path: string): array of byte
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	(ok, dir) := sys->fstat(fd);
	if(ok != 0 || dir.length <= big 0 || dir.length > big MAXREAD)
		return nil;
	n := int dir.length;
	b := array[n] of byte;
	for(t := 0; t < n; ){
		m := sys->read(fd, b[t:], n - t);
		if(m <= 0)
			return nil;
		t += m;
	}
	return b;
}

prefix(p, s: string): int
{
	return len s >= len p && s[0:len p] == p;
}
