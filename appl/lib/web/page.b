implement Page;

#
# A web page.  See module/web/page.m.
#

include "bidi.m";
include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Chans: import draw;
	Display, Image, Point, Rect: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "imagefile.m";
	imageremap: Imageremap;
include "icc.m";
	icc: Icc;
include "animimage.m";
	animimage: Animimage;
	Anim: import animimage;
include "imgload.m";
	imgload: Imgload;
	jpegscaled: Jpegscaled;
include "encoding.m";
	base64: Encoding;
include "keyring.m";
	keyring: Keyring;
include "web/dom.m";
	dom: Dom;
include "web/csp.m";
	csp: Csp;
	Doc: import dom;
include "web/html.m";
	html: Html;
include "web/css.m";
	css: Css;
include "web/style.m";
	style: Style;
include "web/shape.m";
	shape: Shape;
	Outline: import shape;
include "math.m";
	math: Math;
	Vars, Len, St: import style;
	Styles, Env: import style;
include "outlinefont.m";
include "web/fonts.m";
include "web/layout.m";
	layout: Layout;
	Box: import layout;
include "plumbmsg.m";
	plumbmsg: Plumbmsg;
	Msg: import plumbmsg;
include "publicnet.m";
	publicnet: Publicnet;
include "web/smil.m";
	smil: Smil;
include "web/scrollanchor.m";
	scrollanchor: Scrollanchor;
include "web/page.m";

display: ref Display;

# Layout's state is the module's, not a page's: one page lays out or
# paints at a time, so that a page loading behind the one shown, or
# images arriving for it, do not lay out under a paint.  Held for the
# work, never across a fetch.
plk: chan of int;

# One picture decodes at a time.  Threads share the processor, so
# decoding several at once is no faster, and each decoder holds its
# whole image as it works: six at once took GitHub's heap to 123M.
dlk: chan of int;

plkpid := 0;	# the process holding plk
stlk: chan of int;	# (taking it back from one that is gone)

# A page's scripts are killed when the page is left (Browser's
# endrealm), and may be holding plk as they are: a script asking where
# something is lays the page out.  Taken back from a holder that is
# gone, or the next page waits for it forever.
#
# The taker's pid is had first: taken, then asked for (pctl, a call), a
# script killed between the two held plk with no holder recorded, which
# was never taken back.  One that blocked is ready holding it before it
# records itself, and killed then is taken back after Unheld ticks of
# no holder (a live one records itself as soon as it runs).
Unheld: con 8;

plock()
{
	me := sys->pctl(0, nil);
	zero := 0;
	for(;;) {
		alt {
		plk <-= 1 =>
			plkpid = me;
			return;
		<-ptick =>
			;
		}
		# blocked on it, so waiters are served in turn; a tick has one
		# look whether the holder has gone
		h := plkpid;
		if(h != 0)
			zero = 0;
		else if(++zero >= Unheld) {
			zero = 0;
			stlk <-= 1;
			if(plkpid == 0)
				alt {
				<-plk =>
					;
				* =>
					;
				}
			<-stlk;
			continue;
		}
		if(h > 0 && !alive(h)) {
			stlk <-= 1;
			if(plkpid == h && !alive(h)) {
				alt {
				<-plk =>
					plkpid = 0;
				* =>
					;
				}
			}
			<-stlk;
		}
	}
}

ptick: chan of int;

pticker()
{
	for(;;) {
		sys->sleep(250);
		alt {
		ptick <-= 1 =>
			;
		* =>
			;
		}
	}
}

punlock()
{
	plkpid = 0;
	<-plk;
}

# whether process pid is still there.  A process in a name space with
# no devices (a page's realm, which asks for computed styles and boxes)
# cannot see, and takes it that it is: it took the lock from a holder
# very much alive.
alive(pid: int): int
{
	if(progstatus(pid))
		return 1;
	return !progstatus(sys->pctl(0, nil));
}

# by name first: a browser that has given up devices (charon.b's
# nodevices) still has /prog, and cannot attach #p
progstatus(pid: int): int
{
	fd := sys->open(sys->sprint("/prog/%d/status", pid), Sys->OREAD);
	if(fd == nil)
		fd = sys->open(sys->sprint("#p/%d/status", pid), Sys->OREAD);
	if(fd == nil)
		return 0;
	# one that broke is kept, and lets go of nothing
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return 1;
	(nil, f) := sys->tokenize(string buf[0:n], " \t");
	for(i := 0; i < 4 && f != nil; i++)
		f = tl f;
	return f == nil || hd f != "broken";
}

init(d: ref Display): string
{
	plk = chan[1] of int;
	stlk = chan[1] of int;
	dlk = chan[1] of int;
	sys = load Sys Sys->PATH;
	if(ptick == nil) {
		ptick = chan of int;
		spawn pticker();
	}
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	dom = load Dom Dom->PATH;
	csp = load Csp Csp->PATH;
	if(dom != nil && csp != nil)
		csp->init(dom);
	html = load Html Html->PATH;
	css = load Css Css->PATH;
	style = load Style Style->PATH;
	layout = load Layout Layout->PATH;
	math = load Math Math->PATH;
	shape = load Shape Shape->PATH;
	shape->init(style);
	imgload = load Imgload Imgload->PATH;
	icc = load Icc Icc->PATH;	# (without it, images are shown as sRGB)
	animimage = load Animimage Animimage->PATH;	# (without it, a picture that moves shows its first frame)
	imageremap = load Imageremap Imageremap->PATH;
	if((sd := load Svgimage Svgimage->PATH) != nil) {
		sd->init(bufio);
		svgsparel = chan[1] of int;
		svgspare = sd;
	}
	jpegscaled = load Jpegscaled Jpegscaled->PATH;	# (without it, JPEGs decode whole)
	base64 = load Encoding Encoding->BASE64PATH;
	publicnet = load Publicnet Publicnet->PATH;
	if(html == nil || css == nil || style == nil || layout == nil || publicnet == nil || csp == nil)
		return sys->sprint("cannot load modules: %r");
	display = d;
	html->init();
	css->init();
	if((err := style->init()) != nil)
		return err;
	style->setmetrics(fontmetrics);
	style->setnormal(fontnormal);
	style->setic(fontic);
	style->setvch(fontvch);
	if((err = layout->init(d)) != nil)
		return err;
	smilready();	# now: a page's script, whose name space has no /dis, cannot load it
	layout->setmetrics(fontmetrics, fontnormal, fontic);
	if(imageremap != nil)
		imageremap->init(d);
	if(imgload != nil)
		imgload->init(d);
	if(animimage != nil)
		animimage->init(d);
	readsettings();
	return nil;
}

open(url: string, width, height: int): (ref Pg, string)
{
	return request(url, "GET", nil, nil, width, height);
}

request(url, method, reqctype: string, body: array of byte, width, height: int): (ref Pg, string)
{
	return requestfrom(nil, url, method, reqctype, body, width, height);
}

# request, on behalf of the page at from (its frame)
requestfrom(from, url, method, reqctype: string, body: array of byte, width, height: int): (ref Pg, string)
{
	(p, err) := begin0(from, url, method, reqctype, body, width, height, 1, nil);
	if(p == nil)
		return (nil, err);
	images(p);
	return (p, nil);
}

# where a page's time goes (/env/pagetime): each phase of its load,
# said on standard error as it ends
ptime := 0;
pt0 := 0;
stylecheck := 0;	# /env/stylecheck: each restyle checked against the whole computed again
layoutcheck := 0;	# /env/layoutcheck: each rebuild checked against one from nothing
layoutreuse := 1;	# /env/layoutnoreuse: boxes built from nothing each time

phase(what: string)
{
	if(!ptime)
		return;
	t := sys->millisec();
	sys->fprint(sys->fildes(2), "page: %s %d ms\n", what, t - pt0);
	pt0 = t;
}

begin(url, method, reqctype: string, body: array of byte, width, height: int): (ref Pg, string)
{
	return begin0(nil, url, method, reqctype, body, width, height, 1, nil);
}

go(url, method, reqctype: string, body: array of byte, width, height: int, want: ref Want): (ref Pg, string)
{
	return begin0(nil, url, method, reqctype, body, width, height, 2, want);
}

# ---- what a page may have loaded ----
#
# A document that came from the network does not have the browser read
# its own name space.  Only the user does: file: URLs, and names with
# no scheme, are read by fetchfinal as whoever runs the browser, so a
# page linking, framing, redirecting or scripting its way to
# file:///usr/someone/... was shown that file (and anything that reads
# the page for the user, an agent's charon tool, was given it).  from
# is the address of the document that asks, nil when nobody's page
# does (the user typed it, or went back to it).  data: and about: name
# nothing outside themselves and are always loaded; a document made of
# such a URL is whoever wrote the URL, so it asks as the network does.
mayload(from, url: string): int
{
	(ts, nil) := splitscheme(url);
	if(ts == "data" || ts == "about")
		return 1;
	if(from == SVGSELF)
		return 0;
	(fs, nil) := splitscheme(from);
	if(fs == "data" || fs == "about" || fs == "blob" || fs == "javascript")
		from = "http:";
	return publicnet->transitionallowed(from, ts);
}

notallowed(url: string): string
{
	(ts, nil) := splitscheme(url);
	if(ts == "")
		ts = "file";
	return "a page from the network may not open a " + ts + ": address";
}

# page is 1 for a page (a frame's too), 2 for one navigated to; from
# is the page that asks for it, nil if none does
begin0(from, url, method, reqctype: string, body: array of byte, width, height: int, page: int, want: ref Want): (ref Pg, string)
{
	if(want != nil && want.from != nil)
		from = want.from;
	if(!mayload(from, url))
		return (nil, notallowed(url));
	over: list of string;
	if(want != nil)
		over = want.over;
	if(over != nil && mixed(url, over))
		return (nil, "a page sent over https: has no frame sent over http:");
	if(over != nil && page == 2)
		page = 1;	# (what a frame is of is not a person's to have asked for: not saved)
	readsettings();
	(pok, nil) := sys->stat("/env/pagetime");
	ptime = pok >= 0;
	(sck, nil) := sys->stat("/env/stylecheck");
	stylecheck = sck >= 0;
	(lck, nil) := sys->stat("/env/layoutcheck");
	layoutcheck = lck >= 0;
	(lnr, nil) := sys->stat("/env/layoutnoreuse");
	layoutreuse = lnr < 0;
	layout->setreuse(layoutreuse);
	pt0 = sys->millisec();
	data: array of byte;
	ctype, err, final, header: string;
	(scheme, nil) := splitscheme(url);
	if(method == "about" && over != nil)
		(data, ctype, final) = (body, "text/html;charset=utf-8", hd over);	# (a frame's srcdoc, or its blank page: whose page it is in)
	else if(method == "POST" || scheme == "http" || scheme == "https")
		(data, ctype, err, final, header) = webfsp(url, method, reqctype, body, nil, page, over);
	else if((scheme == "file" || scheme == "") && !showable(t := filectype(path := filepath(scheme, url)))) {
		# a local file Charon does not show is not read as a page, as
		# webfs does not fetch one (a font in a frame was laid out as
		# HTML: 340K of it took 30 s and 270MB); navigated to, it is
		# opened by whatever opens it
		if(page != 2)
			return (nil, sys->sprint("%s is %s, which Charon does not show", url, t));
		plumbfile(path);
		(ok, dir) := sys->stat(path);
		size := big 0;
		if(ok >= 0)
			size = dir.length;
		(data, ctype, final) = (openedpage(url, t, path, size), "text/html", url);
	} else
		(data, ctype, err, final) = fetchfinal(from, url, nil);
	phase(sys->sprint("fetched (%d bytes)", len data));
	if(err != nil && len data == 0)
		return (nil, err);	# (webfs gives a failed dial an empty body, not none)
	if(over != nil) {
		if(mixed(final, over))
			return (nil, "a page sent over https: has no frame sent over http:");
		if((why := unframed(header, final, over)) != nil)
			return (nil, why);
	}
	# a redirected page's links are relative to where it is
	p := document1(data, ctype, final, width, height, hdrfield(header, "content-language"), want,
		(hdrfields(header, "content-security-policy"), hdrfields(header, "content-security-policy-report-only"), hdrfields(header, "reporting-endpoints")));
	if(p == nil)
		return (nil, "superseded");
	if((rf := hdrfield(header, "refresh")) != nil)
		p.doc.setattr(1, "\u0000refresh", rf);	# (browser.b's refresh)
	return (p, nil);
}

# each of the values of a header there may be several of, as one
hdrfields(header, name: string): string
{
	r := "";
	(nil, lines) := sys->tokenize(header, "\r\n");
	for(; lines != nil; lines = tl lines) {
		l := hd lines;
		if(prefix(lower(l), name + ":")) {
			if(r != nil)
				r += ", ";
			r += squash(l[len name + 1:]);
		}
	}
	return r;
}

# a header's value, or nil
hdrfield(header, name: string): string
{
	(nil, lines) := sys->tokenize(header, "\r\n");
	for(; lines != nil; lines = tl lines) {
		l := hd lines;
		if(prefix(lower(l), name + ":"))
			return squash(l[len name + 1:]);
	}
	return nil;
}

mods(): (Css, Style, Layout)
{
	return (css, style, layout);
}

# a document already in hand, as if fetched from url: laid out with
# every image it wants, and its frames
parse(data: array of byte, ctype, url: string, width, height: int): ref Pg
{
	readsettings();
	p := document(data, ctype, url, width, height);
	images(p);
	return p;
}

# every image p wants, then its frames
images(p: ref Pg)
{
	if((urls := p.wanted()) != nil) {
		pics: list of ref Pic;
		no := urls;
		urls = let(p, "img-src", urls);
		for(; no != nil; no = tl no)
			if(!member(hd no, urls))
				pics = picture(hd no, nil, nil, REFUSED) :: pics;
		got := came(p, "img-src", fetchall(p.url, urls, ACCEPTIMAGE));
		phase(sys->sprint("images fetched (%d)", len got));
		for(; got != nil; got = tl got) {
			g := hd got;
			pics = picture(g.url, g.data, g.ctype, g.err) :: pics;
		}
		phase("images decoded");
		p.install(pics);
		phase("images placed");
	}
	p.frames();
	phase("frames");
}

# the document and its style sheets, laid out with no images yet
document(data: array of byte, ctype, url: string, width, height: int): ref Pg
{
	return document1(data, ctype, url, width, height, nil, nil, (nil, nil, nil));
}

# lang: the Content-Language the server gave, the document's language
# where no <meta> gives one (lang-selector-005)
# want: nil is returned once it is no longer wanted
document1(data: array of byte, ctype, url: string, width, height: int, lang: string, want: ref Want, cspl: (string, string, string)): ref Pg
{
	if(unwanted(want))
		return nil;
	charset := param(ctype, "charset");
	(fe, fp) := (frameel, framepg);
	(frameel, framepg) = (0, nil);
	if(want != nil && want.over != nil)	# (a live frame's)
		(fe, fp) = (want.fe, want.fp);
	scripting := setting("scripts") == "on" && !(fp != nil && noscripts(fp.doc, fe));
	html->scripting(scripting);
	p := ref Pg(url, nil, Styles.new(), nil, nil,
		ref Env(width, height, pxscale, 0, 0, 0, 0, 0, 0, scripting, nil, 0, 0), nil, width, height, nil, nil, nil, nil, nil, 0, nil, nil, nil, 0, 0, nil, nil, nil, 0, nil, 0, nil, nil, nil, 0, 0, nil, nil, (0, 0), 0, nil, nil, nil, nil, 0, 0, nil, 0, nil, 0, nil, 0, 0, 0.0, nil, 0, 0, 0, nil, nil, nil, 0, nil, ctype, nil, nil, 0, 0, nil, nil, nil, nil, 0, nil);
	if(prefix(lower(ctype), "text/plain")) {
		# as a page of its own bytes, so that its charset applies
		p.doc = html->parse(escapebytes(data), charset, url);
	} else if(prefix(lower(ctype), "image/svg+xml"))
		p.doc = html->parsexml(data, charset, url);	# a document, with its styles, links and scripts
	else if(prefix(lower(ctype), "image/")) {
		p.doc = html->parsestring("<body style='margin:0'><img src=\"" + url + "\">", url);
	} else if(isxml(ctype))
		p.doc = html->parsexml(data, charset, url);
	else {
		# (a frame's that says none is its page's, of one origin: HTML 13.2.3.2)
		if(fp != nil && html->declared(data, charset) == nil && mayread(fp.doc.url, url))
			charset = fp.doc.charset;
		p.doc = html->parse(data, charset, url);
	}
	d := p.doc;
	policies(p, fp, cspl, want != nil && want.over != nil && tl want.over == nil);
	d.scripted = scripting && (fp == nil || want != nil && want.over != nil && (setting("framescripts") == "on" || setting("framescripts") == "same" && (url == hd want.over || mayread(hd want.over, url))));
	if(fp != nil)
		framegives(p, fp, fe);
	if(want != nil && want.over != nil && (fp.doc.nodes[fe].tag == Dom->Tobject || fp.doc.nodes[fe].tag == Dom->Tembed))
		for(k := d.nodes[1].first; k != 0; k = d.nodes[k].next)
			if(d.nodes[k].ns == Dom->SVG && d.nodes[k].name == "svg")
				d.setattr(k, "\u0000fills", "");	# as large as the <object>, which was sized by it (layout.b's replaced)
	if(d.lang == nil && lang != nil) {
		for(k := 0; k < len lang; k++)
			if(lang[k] == ',') {
				lang = squash(lang[0:k]);	# the first of a list
				break;
			}
		d.lang = lang;
	}
	phase(sys->sprint("parsed (%d nodes)", d.n));
	# <base href>: what the document's relative URLs are resolved
	# against (d.url), not where it is.  It was made the page's address
	# too: a page saying <base href="file:///usr/x/"> was then a file:
	# page to everything that asked, its scripts given that directory,
	# and the address shown for it whatever the page chose.
	if((b := d.find(1, Dom->Tbase)) != 0 && (h := d.attr(b, "href")) != nil) {
		h = style->resolveurl(url, h);
		if(csp->url(d, "base-uri", b, h, 0))
			d.url = h;
	}
	if((t := d.find(1, Dom->Ttitle)) != 0)
		p.title = squash(d.textof(t));
	if(unwanted(want))
		return nil;
	declarative(d);
	animated(p, d);
	if(p.env.focus == 0)
		p.env.focus = autofocus(d);
	loadsheets(p);
	phase("style sheets");
	if(breaking())	# (a fuzzer's: the raise keeps its frames, and the lock)
		dress(p, want);
	else {
		{
			dress(p, want);
		} exception e {
		"*" =>
			# A page that could not be made (no memory to style it or
			# lay it out) is nobody's to close: whoever asked for it is
			# given the error and no page.  But it owns the web fonts
			# from loadfonts on, and whatever of its tree was built, and
			# kept them, its document and its boxes, for good: each load
			# that failed for want of memory took what memory it had
			# used with it.
			{
				p.close();
			} exception {
			"*" =>
				;
			}
			raise e;
		}
	}
	if(unwanted(want)) {
		p.close();
		return nil;
	}
	return p;
}

# p's document's policies: its server's (kept to, and only told of), its
# own, and those of the page it is in where it was made of no answer of
# a server's (HTML 7.1.4)
policies(p, fp: ref Pg, l: (string, string, string), top: int)
{
	(keep, tell, ends) := l;
	d := p.doc;
	if(fp != nil && fp.doc.policies != nil) {
		(scheme, nil) := splitscheme(p.url);
		# (a srcdoc's address is its page's: no other is in itself)
		if(scheme == "about" || scheme == "data" || scheme == "blob" || unfrag(p.url) == unfrag(fp.url))
			csp->give(d, fp.doc, top);
	}
	if(keep != nil) {
		d.setattr(1, "\u0000csp", keep);	# (lib/js/csp.js)
		csp->add(d, keep, 0, 0, p.url);
	}
	if(tell != nil) {
		d.setattr(1, "\u0000cspro", tell);
		csp->add(d, tell, 1, 0, p.url);
	}
	if(ends != nil)
		d.setattr(1, "\u0000reports", ends);	# (where they may say reports go)
	csp->metas(d, p.url);
	if(keep != nil || tell != nil)
		csp->hide(d);
}

# those of urls the page's policies let it have as what
let(p: ref Pg, what: string, urls: list of string): list of string
{
	if(p.doc.policies == nil)
		return urls;
	r: list of string;
	for(; urls != nil; urls = tl urls)
		if(csp->url(p.doc, picturesrc(p.doc, what, hd urls), 0, hd urls, 0))
			r = hd urls :: r;
	return r;
}

# the directive picture u of d is under: an <object>'s or an <embed>'s
# is that of what they show, whatever it is (CSP 3 6.1.9)
picturesrc(d: ref Dom->Doc, what, u: string): string
{
	if(what != "img-src")
		return what;
	for(i := 1; i < d.n; i++)
		if(((t := d.nodes[i].tag) == Dom->Tobject || t == Dom->Tembed) && d.nodes[i].kind == Dom->Element) {
			a := "data";
			if(t == Dom->Tembed)
				a = "src";
			if((s := d.attr(i, a)) != nil && d.encquery(style->resolveurl(d.url, s)) == u)
				return "object-src";
		}
	return what;
}

# what has come, less what a server sent on to where the policies let nothing be had from
came(p: ref Pg, what: string, got: list of ref Got): list of ref Got
{
	if(p.doc.policies == nil)
		return got;
	r: list of ref Got;
	for(; got != nil; got = tl got)
		if((hd got).final == nil || (hd got).final == (hd got).url || csp->led(p.doc, picturesrc(p.doc, what, (hd got).url), 0, (hd got).url, (hd got).final))
			r = hd got :: r;
	return r;
}

unwanted(want: ref Want): int
{
	return want != nil && !want.on;
}

# a document's fonts, objects, styles and boxes, made
dress(p: ref Pg, want: ref Want)
{
	if(unwanted(want))
		return;
	loadfonts(p, 0);
	phase("fonts");
	findobjects(p);
	phase("objects");
	plockp(p);
	# Its turn has come, perhaps long after another page took its place:
	# one left meanwhile was laid out all the same, for nobody, and a
	# page asked for after ten others waited for the ten.
	if(unwanted(want)) {
		pdone(p);
		return;
	}
	if(breaking())
		dress1(p);
	else {
		{
			dress1(p);
		} exception e {
		"*" =>
			pdone(p);
			raise e;
		}
	}
	pdone(p);
}

dress1(p: ref Pg)
{
	style->settimes(p.times);
	style->setcontainers(p.cqs);
	style->setstate(p.state);
	p.computed = computeof(p);
	phase("styles computed");
	rebuild(p);
	phase("laid out");
}

# whether /env/charonbreak is set: a fuzzer's, for which a raise is
# left to break the process where it was, its stack whole
breakset := -1;
breaking(): int
{
	if(breakset < 0) {
		breakset = 0;
		fd := sys->open("/env/charonbreak", Sys->OREAD);
		b := array[8] of byte;
		if(fd != nil && (n := sys->read(fd, b, len b)) > 0 && int string b[0:n] != 0)
			breakset = 1;
	}
	return breakset;
}

# Build the boxes again from the computed styles, with the images the
# page has, and lay them out.  Under plk.
rebuild(p: ref Pg)
{
	# styles as the document now is: its scripts may have changed it
	# since (the page is laid out when painted, not after each of their
	# tasks), and an image coming in builds it again
	if(p.closed)
		return;
	pt0 = sys->millisec();	# (not the time since the last)
	held: list of ref Scrollanchor->Held;
	outs: array of byte;	# what was out of flow
	if(p.root != nil && !incq && (p.wy != 0 || p.wx != 0 || p.scrolls != nil) && loadanchors()) {
		curdoc = p.doc;
		held = scrollanchor->choice(p.root, inwindow(p));
		if(held != nil)
			outs = outofflow(p);
	}
	if(p.computed == nil || p.doc.nchanged != 0 || len p.computed.st < p.doc.n)
		styleagain(p);
	phase("rebuild: styles");
	bgpage = nil;	# its background images, again with any new ones
	usebg(p);
	old := p.root;
	objs := p.objects;
	for(pl := p.pics; pl != nil; pl = tl pl)
		if((hd pl).img == nil && (hd pl).svg == nil)
			objs = (0, Layout->Obroken, (hd pl).url) :: objs;
	layout->setobjects(objs);
	layout->setenv(p.env);
	p.root = layout->build(p.doc, p.computed);
	phase("rebuild: boxes built");
	if(old != nil)
		carryimages(p, old, p.root);
	applypics(p, p.root);
	phase("rebuild: images");
	layout->setscrolls(p.scrolls);
	layout->setpins(p.pins);
	layout->setcolstate(p.state);
	layout->settouched(p.touched);
	layout->lay(p.root, p.width, p.height);
	if(!p.wheeling)
		autos(p, layout->autoscrolls());
	phase("rebuild: laid out");
	fitimages(p, p.root);
	phase("rebuild: images fitted");
	if(old != nil && svgdoc == p.doc && svgdocgen == p.doc.gen && drawingneeds(p) == nil) {
		# (only while the document is as it was: a change inside an svg,
		# or to what its rules match, draws it again, from markup its
		# picture is kept by: svg-attr-case-sensitivity)
		svgs := array[p.doc.n] of ref Image;
		if(inlinesvgs(p, old, svgs))
			carrysvgs(p, svgs, p.root);	# after: an inline SVG's picture is not its size
	}
	phase("rebuild: svgs carried");
	# (its inline svgs are drawn when it is painted: a script that
	# asks where things are after each change waits for none)
	p.undrawn = 1;
	(svgdoc, svgdocgen) = (p.doc, p.doc.gen);
	if(layoutcheck && old != nil)
		checklayout(p);
	layout->discard(old, p.root);
	old = nil;
	if(!incq)
		cqpass(p);
	for(; held != nil; held = tl held)
		hold(p, hd held, outs);
}

# what a layout has scrolled itself, and has gone from where it was
autos(p: ref Pg, l: list of (int, int, int))
{
	if(p.autos == nil && l == nil)
		return;
	for(n := l; n != nil; n = tl n) {
		(k, x, y) := hd n;
		(ox, oy) := (0, 0);
		for(o := p.autos; o != nil; o = tl o)
			if((hd o).t0 == k)
				(nil, ox, oy) = hd o;
		if((x != ox || y != oy) && k != 0) {
			for(m := p.automoved; m != nil && hd m != k; m = tl m)
				;
			if(m == nil)
				p.automoved = k :: p.automoved;
		}
	}
	p.autos = l;
	# (it stays there when it has no target to go to any more)
	for(n = l; n != nil; n = tl n)
		if((hd n).t0 > 0)
			for(t := p.scrolls; ; t = tl t)
				if(t == nil || (hd t).t0 == (hd n).t0) {
					if(t == nil)
						p.scrolls = hd n :: p.scrolls;
					else if((hd t).t1 != (hd n).t1 || (hd t).t2 != (hd n).t2) {
						sl: list of (int, int, int);
						for(o := p.scrolls; o != nil; o = tl o)
							if((hd o).t0 == (hd n).t0)
								sl = hd n :: sl;
							else
								sl = hd o :: sl;
						p.scrolls = sl;
					}
					break;
				}
}

# what its window shows of p, held as far as it has been
inwindow(p: ref Pg): Rect
{
	o := Point(p.wx + p.shiftx, p.wy + p.shift);
	return Rect(o, o.add(Point(p.width, p.height)));
}

# which elements are out of flow, as last styled: 1 in it, 2 out, 0 not styled
outofflow(p: ref Pg): array of byte
{
	c := p.styled;
	if(c == nil)
		return nil;
	a := array[len c.st] of {* => byte 0};
	for(i := 0; i < len a; i++)
		if((s := c.st[i]) != nil)
			a[i] = byte (1 + (s.position == Style->Pabsolute || s.position == Style->Pfixed));
	return a;
}

# whether anything in scroller n (0: the page) has gone in or out of
# flow: a scroller is then left where it is (Scroll Anchoring 2.3)
switched(p: ref Pg, n: int, was: array of byte): int
{
	now := outofflow(p);
	for(i := 0; i < len was && i < len now; i++)
		if(was[i] != now[i] && was[i] != byte 0 && now[i] != byte 0) {
			if(n <= 0)
				return 1;
			for(a := i; a != 0 && a < p.doc.n; a = p.doc.nodes[a].parent)
				if(a == n)
					return 1;
		}
	return 0;
}

loadanchors(): int
{
	if(scrollanchor == nil && (scrollanchor = load Scrollanchor Scrollanchor->PATH) != nil)
		scrollanchor->init(layout);
	return scrollanchor != nil;
}

# a scroller moved by as much as its anchor has gone
hold(p: ref Pg, h: ref Scrollanchor->Held, was: array of byte)
{
	(dx, dy) := scrollanchor->moved(p.root, inwindow(p), h);
	for(al := p.autos; al != nil; al = tl al)	# (or is where its scroll-initial-target has it)
		if((hd al).t0 == h.scroller) {
			for(t := p.touched; t != nil && hd t != h.scroller; t = tl t)
				;
			if(t == nil)
				return;
		}
	if(h.scroller != 0)
		for(tl1 := layout->snaptargets(p.doc); tl1 != nil; tl1 = tl tl1)
			if((hd tl1).t0 == h.scroller) {	# (it has gone with what it is snapped to: Scroll Snap 1 6.2)
				if((hd tl1).t1 != 0)
					dx = 0;
				if((hd tl1).t2 != 0)
					dy = 0;
			}
	if(dx == 0 && dy == 0 || switched(p, h.scroller, was))
		return;
	if(h.scroller == 0) {
		p.shiftx += dx;
		p.shift += dy;
		if(p.wy + p.shift < 0)
			p.shift = -p.wy;
		return;
	}
	for(l := layout->boxes(p.root, h.scroller); l != nil; l = tl l) {
		(sx, sy, cw, nil, nil, nil) := layout->scrollof(hd l);
		if((hd l).pse != 0 || cw == 0)
			continue;
		(ax, ay) := layout->scrollto(hd l, sx + dx, sy + dy);
		sl: list of (int, int, int);
		for(o := p.scrolls; o != nil; o = tl o)
			if((hd o).t0 != h.scroller)
				sl = hd o :: sl;
		p.scrolls = (h.scroller, ax, ay) :: sl;
		return;
	}
}

# @container conditions are of the containers' sizes, which only a
# layout knows: styles computed with the sizes the last one gave (the
# viewport's at first), the page is styled and laid out again, twice at
# most, while a condition was asked and a container's size changed
# (Vercel's hero, a row at @lg, was all its variants at once)
incq := 0;
cqpass(p: ref Pg)
{
	timed := 0;
	for(pass := 0; pass < 8; pass++) {	# (one container in another: a pass each)
		cq := style->containersasked() || p.cqs != nil;
		if(!timed && movetimes(p)) {
			timed = 1;	# (once: what it moves may be what it is timed by)
			styleagain(p);
			incq = 1;
			{
				rebuild(p);
			} exception e {
			"*" =>
				incq = 0;
				raise e;
			}
			incq = 0;
			phase("rebuild: scroll timelines");
			if(cq)
				style->setcqasked();
			continue;
		}
		asked := style->stateasked();
		if(asked & 2)
			p.boxasked = 1;
		if((asked || p.state != nil) && (ns := statenow(p)) != nil &&
		   !samestate(p, ns)) {
			# :target-current, a scroll button's :enabled (Overflow 5 §3):
			# where the targets are and how far it is scrolled
			p.state = ns;
			style->setstate(ns);
			p.computed = computeof(p);
			incq = 1;
			{
				rebuild(p);
			} exception e {
			"*" =>
				incq = 0;
				raise e;
			}
			incq = 0;
			phase("rebuild: scroll state");
			continue;
		}
		if(!cq)
			return;
		sizes := array[p.doc.n] of {* => (-1, -1)};
		if(!cqsizes(p.root, sizes))
			return;
		if(p.cqs != nil && len p.cqs == len sizes) {
			same := 1;
			for(i := 0; i < len sizes && same; i++)
				if(sizes[i].t0 != p.cqs[i].t0 || sizes[i].t1 != p.cqs[i].t1)
					same = 0;
			if(same)
				return;
		}
		p.cqs = sizes;
		style->settimes(p.times);
		style->setcontainers(p.cqs);
		style->setstate(p.state);
		p.computed = computeof(p);
		incq = 1;
		{
			rebuild(p);
		} exception e {
		"*" =>
			incq = 0;
			raise e;
		}
		incq = 0;
		phase("rebuild: containers");
	}
}

# what the page's styles may ask of its scrollers, as it is now
statenow(p: ref Pg): array of int
{
	r := layout->scrollstate(p.root, p.computed, p.vx, p.vy);
	for(l := p.dirs; l != nil; l = tl l) {
		(n, d) := hd l;
		if(n == 0)
			n = p.doc.root();
		if(n > 0 && n < len r / 2)
			r[len r / 2 + n] |= d << Style->CSscrolled;
	}
	return r;
}

# where p's scroll-driven animations are, as it is laid out and
# scrolled now: whether any moved, their elements then to be styled
# again
movetimes(p: ref Pg): int
{
	new := style->timelinesasked(p.doc);
	if(new == nil && p.asks == nil)
		return 0;
	fresh := new;
	for(l := p.asks; l != nil; l = tl l) {	# (those not styled since)
		a := hd l;
		styled := a.n >= p.doc.n || a.n >= len p.computed.st || p.computed.st[a.n] == nil;
		for(m := fresh; m != nil && !styled; m = tl m)
			styled = (hd m).n == a.n && (hd m).pse == a.pse;
		if(!styled)
			new = a :: new;
	}
	p.asks = new;
	curdoc = p.doc;
	times := layout->timelines(p.root, p.asks, p.vx, p.vy);
	moved := 0;
	for(l = p.asks; l != nil; l = tl l) {
		(a, b) := (timeof(p.times, (hd l).key), timeof(times, (hd l).key));
		if(a == nil && b == nil || a != nil && b != nil && a.p == b.p && a.atend == b.atend && sameoffs(a.offs, b.offs))
			continue;
		if(a != nil && b != nil && sameoffs(a.offs, b.offs) && (a.p < 0.0 && b.p < 0.0 || a.p > 1.0 && b.p > 1.0))
			continue;	# (before it, or past it)
		moved = 1;
		dom->restyle(p.doc, (hd l).n);
	}
	p.times = times;
	style->settimes(times);
	return moved;
}

sameoffs(a, b: list of real): int
{
	for(; a != nil && b != nil; (a, b) = (tl a, tl b))
		if(hd a != hd b)
			return 0;
	return a == nil && b == nil;
}

timeof(l: list of ref Style->Tltime, key: string): ref Style->Tltime
{
	for(; l != nil; l = tl l)
		if((hd l).key == key)
			return hd l;
	return nil;
}

# what the page's drawings show or are filtered by that is fetched: come
# since, it changes them
drawingneeds(p: ref Pg): list of string
{
	r: list of string;
	for(i := 1; i < p.doc.n && i < len p.computed.st; i++)
		if(p.doc.nodes[i] != nil && p.doc.nodes[i].ns == Dom->SVG)
			r = cat(drawingurls(p, i), r);
	return r;
}

# whether a is the state the page was styled for, in what its styles ask
samestate(p: ref Pg, a: array of int): int
{
	b := p.state;
	if(len a != len b)
		return 0;
	n := len a;
	if(!p.boxasked)
		n /= 2;
	for(i := 0; i < n; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

# each query container's content box, by node; whether there is one
cqsizes(b: ref Box, sizes: array of (int, int)): int
{
	any := 0;
	if(b.node > 0 && b.node < len sizes && b.st != nil && b.st.cqtype != 0) {
		sizes[b.node] = (b.w - b.bl - b.br - b.pl - b.pr, b.h - b.bt - b.bb - b.pt - b.pb);
		if(b.st.xposed)	# (laid out turned)
			sizes[b.node] = (b.h - b.bt - b.bb - b.pt - b.pb, b.w - b.bl - b.br - b.pl - b.pr);
		any = 1;
	}
	for(l := layout->inner(b); l != nil; l = tl l)
		any |= cqsizes(hd l, sizes);
	return any;
}

# a script asks where something is that content-visibility: hidden
# skips (Contain 2 4.1: its layout is then made): with its boxes and
# all the others' the page's root, till reskip.  0 if n is not there
Pg.unskip(p: self ref Pg, n: int): int
{
	if(p.skipped != nil || p.root == nil || !(p.skips(n) & 1))
		return 0;
	p.take();
	{
		if(p.whole == nil || p.wholegen != p.doc.gen) {
			p.whole = nil;
			layout->setreuse(0);
			layout->setunskip(1);
			fresh := layout->build(p.doc, p.computed);
			layout->setunskip(0);
			layout->setreuse(layoutreuse);
			carryimages(p, p.root, fresh);
			applypics(p, fresh);
			layout->setscrolls(p.scrolls);
			layout->setpins(p.pins);
			layout->setcolstate(p.state);
			layout->lay(fresh, p.width, p.height);
			(p.whole, p.wholegen) = (fresh, p.doc.gen);
		}
		(p.skipped, p.root) = (p.root, p.whole);
	} exception e {
	"*" =>
		layout->setunskip(0);
		layout->setreuse(layoutreuse);
		p.give();
		raise e;
	}
	p.give();
	return 1;
}

# whether what n is in has its contents skipped: 1 by being hidden, 2
# by being far from the view
Pg.skips(p: self ref Pg, n: int): int
{
	if(!(style->cisautos() & 6) || n <= 0 || n >= p.doc.n || p.computed == nil)
		return 0;
	d := p.doc;
	fl := dom->flat(d);
	r := 0;
	for(k := 0; k < 100000; k++) {
		if(fl != nil && n < len fl.parent)
			n = fl.parent[n];
		else
			n = d.nodes[n].parent;
		if(n == 0)
			break;
		if(n < len p.computed.st && (st := p.computed.st[n]) != nil && st.cvis >= 2)
			r |= st.cvis - 1;
	}
	return r;
}

Pg.reskip(p: self ref Pg)
{
	if(p.skipped != nil)
		(p.root, p.skipped) = (p.skipped, nil);
}

# a test's (/env/layoutcheck): the boxes built and laid out again from
# nothing, compared with what the rebuild made, line by line
checklayout(p: ref Pg)
{
	layout->setreuse(0);
	fresh := layout->build(p.doc, p.computed);
	layout->setreuse(layoutreuse);
	carryimages(p, p.root, fresh);
	applypics(p, fresh);
	layout->setscrolls(p.scrolls);
	layout->setpins(p.pins);
	layout->setcolstate(p.state);
	layout->lay(fresh, p.width, p.height);
	fitimages(p, fresh);
	carrysvgs1(p, p.root, fresh);
	inlinesvg(p, fresh);
	a := layout->dump(p.root);
	b := layout->dump(fresh);
	if(a == b) {
		sys->fprint(sys->fildes(2), "page: layout checked: same (%d lines)\n", nlines(a));
		return;
	}
	(nil, la) := sys->tokenize(a, "\n");
	(nil, lb) := sys->tokenize(b, "\n");
	k := 0;
	while(la != nil && lb != nil && hd la == hd lb) {
		la = tl la;
		lb = tl lb;
		k++;
	}
	wa, wb: string;
	if(la != nil) wa = hd la;
	if(lb != nil) wb = hd lb;
	sys->fprint(sys->fildes(2), "page: layout differs at line %d: rebuilt %q, fresh %q\n", k, wa, wb);
}

nlines(s: string): int
{
	n := 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '\n')
			n++;
	return n;
}

carrysvgs1(p: ref Pg, src, dst: ref Box)
{
	svgs := array[p.doc.n] of ref Image;
	if(inlinesvgs(p, src, svgs))
		carrysvgs(p, svgs, dst);
}

# Layout keeps one table of background images: the page that last
# painted or laid out's.
bgpage: ref Pg;

usebg(p: ref Pg)
{
	if(bgpage == p)
		return;
	layout->clearbgimages();
	for(l := p.pics; l != nil; l = tl l) {
		pic := hd l;
		if(pic.img != nil) {
			layout->setbgimage(pic.url, pic.img);
			if(pic.raw != nil && rawok(p.url, pic.url))
				layout->setbgimage("\u0000raw " + pic.url, pic.raw);	# (layout's RAW)
			if(pic.svg != nil)
				layout->setbgsvg(pic.url, pic.svg);
		}
	}
	bgpage = p;
}

Pg.wanted(p: self ref Pg): list of string
{
	urls: list of (string, int);
	plockp(p);
	{
		curdoc = p.doc;
		ny := array[p.doc.n + 1] of {* => -1};
		nodetops(p.root, ny);
		lazy := p.lazy && !p.allimages;
		for(l := replacedboxes(p.root, nil); l != nil; l = tl l) {
			b := hd l;
			if(b.url != nil && b.url[0] == 0)
				continue;	# (a canvas's bitmap)
			y := boxtop(b);
			if(lazy && b.url != nil && (p.lazy == 2 || !nearview(p, y, b.h)) && islazy(p.doc, b.node))
				continue;	# later, should the view come near it
			urls = (b.url, y) :: urls;
		}
		for(ol := newobjects(p); ol != nil; ol = tl ol)
			urls = ((hd ol).t1, 0) :: urls;
		# none if styling was refused (a zoom drops what it had, and the
		# realm's share was spent): the images of the boxes there are
		c := p.computed;
		svgs := svgin(p.doc);
		if(p.lazy && setting("scripts") == "on")
			urls = hiddenimages(p, ny, urls);
		for(i := 0; c != nil && i < len c.st; i++) {
			if(c.st[i] == nil && (!svgs || !drawingnode(p, i)))
				continue;	# (most: a page's scripts leave nodes out of it behind them)
			y := Unplaced;
			if(i < len ny && ny[i] >= 0)
				y = ny[i];
			if(c.st[i] != nil && c.st[i].display != Style->Dnone)
				for(lb := layout->bgurls(c.st[i]); lb != nil; lb = tl lb)
					urls = (hd lb, y) :: urls;
			for(lf := drawingurls(p, i); lf != nil; lf = tl lf)
				urls = (hd lf, y) :: urls;
			if(c.before != nil && c.before[i] != nil)
				for(la := layout->bgurls(c.before[i]); la != nil; la = tl la)
					urls = (hd la, y) :: urls;
			if(c.after != nil && c.after[i] != nil)
				for(lc := layout->bgurls(c.after[i]); lc != nil; lc = tl lc)
					urls = (hd lc, y) :: urls;
			for(lp := pseudobgurls(c, i); lp != nil; lp = tl lp)
				urls = (hd lp, y) :: urls;
		}
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	click := !p.allimages && setting("images") == "click";
	r: list of (string, int);
	n := 0;
	for(; urls != nil; urls = tl urls) {
		(u, y) := hd urls;
		if(u == nil || picof(p, u) != nil)
			continue;
		if(!mayload(p.url, u))
			continue;	# not this page's to have: never fetched
		if(click && !local(u) && !member(u, p.asked))
			continue;
		for(t := r; t != nil; t = tl t)
			if((hd t).t0 == u)
				break;
		if(t == nil) {
			r = (u, y) :: r;
			n++;
		}
	}
	return toptobottom(r, n);
}

# Pictures are fetched and decoded in the order wanted gives them, a
# few at a time: from the top of the page down, so the ones a page
# opens on are not behind a long page's last (CNN's front page: 72
# pictures, ten seconds of them).  Where it is not laid out, last.
Unplaced: con 1 << 30;

toptobottom(l: list of (string, int), n: int): list of string
{
	a := array[n] of (string, int);
	for(i := n - 1; i >= 0 && l != nil; i--) {
		a[i] = hd l;
		l = tl l;
	}
	# insertion sort, stable: those at the same height in the order found
	for(i = 1; i < n; i++)
		for(j := i; j > 0 && a[j].t1 < a[j-1].t1; j--)
			(a[j], a[j-1]) = (a[j-1], a[j]);
	r: list of string;
	for(i = n - 1; i >= 0; i--)
		r = a[i].t0 :: r;
	return r;
}

# How near the view an <img loading=lazy> is fetched: Chrome's margin
LAZYMARGIN: con 1250;	# CSS px

# whether a box at y, h tall, is within LAZYMARGIN of the view
nearview(p: ref Pg, y, h: int): int
{
	m := int (real LAZYMARGIN * pxscale);
	return y < p.view + p.height + m && y + h > p.view - m;
}

# the images no box shows, which a script may be waiting for: one hidden
# until its load event shows it, one drawn on a canvas
hiddenimages(p: ref Pg, ny: array of int, urls: list of (string, int)): list of (string, int)
{
	d := p.doc;
	layout->imgstyles(d, p.computed);
	for(i := 2; i < d.n; i++) {
		nd := d.nodes[i];
		if(nd == nil || nd.kind != Dom->Element || nd.tag != Dom->Timg && !(nd.tag == Dom->Tinput && lower(d.attr(i, "type")) == "image") || nd.ns != Dom->HTML || islazy(d, i) || !attached(d, i) || intemplate(d, i))
			continue;
		if(i < len ny && ny[i] >= 0)
			continue;	# (shown: it has a box)
		if((src := layout->imgsrc(d, i)) != nil)
			urls = (d.encquery(style->resolveurl(d.url, src)), Unplaced) :: urls;
	}
	return urls;
}

# in a <template>'s contents, where nothing is fetched (HTML 4.12.3)
intemplate(d: ref Doc, n: int): int
{
	for(n = d.nodes[n].parent; n > 1; n = d.nodes[n].parent)
		if(d.nodes[n].tag == Dom->Ttemplate && d.nodes[n].ns == Dom->HTML)
			return 1;
	return 0;
}

islazy(d: ref Doc, n: int): int
{
	if(n <= 0 || n >= len d.nodes)
		return 0;
	nd := d.nodes[n];
	return nd.tag == Dom->Timg && nd.ns == Dom->HTML && lower(d.attr(n, "loading")) == "lazy";
}

# a box's top in page coordinates (an absolutely positioned box's
# parent is its containing block, so the sum holds for it too)
boxtop(b: ref Box): int
{
	y := 0;
	for(; b != nil; b = b.parent)
		y += b.y;
	return y;
}

# each node's highest box's top, -1 for one with none
nodetops(b: ref Box, ny: array of int)
{
	if(b.node > 0 && b.node < len ny) {
		y := boxtop(b);
		if(ny[b.node] < 0 || y < ny[b.node])
			ny[b.node] = y;
	}
	for(i := 0; i < len b.kids; i++)
		nodetops(b.kids[i], ny);
	if(b.orth != nil)
		nodetops(b.orth, ny);
}

Pg.want(p: self ref Pg, n: int): list of string
{
	if(p.root == nil || setting("images") != "click")
		return nil;
	urls: list of string;
	plockp(p);
	{
		urls = want1(p, n);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	ok: list of string;
	for(; urls != nil; urls = tl urls)
		if(mayload(p.url, hd urls))
			ok = hd urls :: ok;
	return ok;
}

want1(p: ref Pg, n: int): list of string
{
	curdoc = p.doc;
	boxes := replacedboxes(p.root, nil);
	# where n's image is: its box's centre.  Pages lay a placeholder
	# over the picture for their scripts to take away (BBC's), so what
	# a click there asks for is every image shown at that point.
	at: Point;
	found := 0;
	for(l := boxes; l != nil; l = tl l) {
		b := hd l;
		if(b.node == n && b.url != nil && b.img == nil) {
			at = Point(b.x + b.w/2, b.y + b.h/2);
			found = 1;
			break;
		}
	}
	urls: list of string;
	if(found)
		for(l = boxes; l != nil; l = tl l) {
			b := hd l;
			if(b.url == nil || b.img != nil || picof(p, b.url) != nil || member(b.url, urls))
				continue;
			if(at.x >= b.x && at.x < b.x + b.w && at.y >= b.y && at.y < b.y + b.h) {
				urls = b.url :: urls;
				if(!member(b.url, p.asked))
					p.asked = b.url :: p.asked;
			}
		}
	return urls;
}

Pg.shown(p: self ref Pg, urls: list of string): list of (string, int, int)
{
	r: list of (string, int, int);
	plockp(p);
	{
		curdoc = p.doc;
		boxes := replacedboxes(p.root, nil);
		bgs := bgurls(p);	# a background is tiled at its own size
		for(; urls != nil; urls = tl urls) {
			u := hd urls;
			if(member(u, bgs))
				continue;
			(w, h) := (0, 0);
			unknown := 0;
			for(l := boxes; l != nil; l = tl l) {
				b := hd l;
				if(b.url != u)
					continue;
				(bw, bh) := layout->objectbox(b);
				if(bw <= 1 && bh <= 1) {
					unknown = 1;	# a box not yet sized: the image says how big
					continue;
				}
				if(bw > w)
					w = bw;
				if(bh > h)
					h = bh;
			}
			if(!unknown && (w > 1 || h > 1))
				r = (u, w, h) :: r;
		}
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return r;
}

fetchwanted(p: ref Pg)
{
	images(p);
}

Pg.wantall(p: self ref Pg)
{
	p.allimages = 1;
}

# an image that costs no fetch
local(u: string): int
{
	return prefix(lower(u), "data:") || prefix(lower(u), "file:");
}

Pg.install(p: self ref Pg, pics: list of ref Pic)
{
	fresh: list of ref Pic;
	for(; pics != nil; pics = tl pics) {
		pic := hd pics;
		if(pic == nil || picof(p, pic.url) != nil)
			continue;
		if(pic.err != nil)
			p.errors = pic.url + ": " + pic.err :: p.errors;
		p.pics = pic :: p.pics;
		fresh = pic :: fresh;
	}
	nexts := len p.exts;
	extuses(p, fresh);
	plockp(p);
	{
		if(objectsgot(p))
			nexts = -1;
		# pictures whose boxes their pixels cannot resize go straight
		# into them; any other is laid out with the page again (a long
		# Wikipedia article's 15 images were five 500ms relayouts)
		if(!placed(p, fresh) || len p.exts != nexts)
			rebuild(p);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
}

# put the fresh pictures in their boxes with no relayout, if that is
# all they change: each shown by boxes already, only by boxes whose width
# and height are both lengths (an <img width height>), and the document unchanged
# since it was laid out; an SVG is then drawn at its box's size, as a
# rebuild draws it.  A background, a mask or a border image only
# paints (from layout's table, made again): unless it is also a
# list-style-image, which sizes its marker, it needs no relayout either
placed(p: ref Pg, fresh: list of ref Pic): int
{
	# nothing new: laid out again as before, which a caller may be
	# asking for (an install of pictures it had already)
	if(fresh == nil)
		return 0;
	if(p.root == nil || p.computed == nil || p.doc.nchanged != 0 || len p.computed.st < p.doc.n)
		return 0;
	curdoc = p.doc;
	bgs := bgurls(p);
	boxes := replacedboxes(p.root, nil);
	for(l := fresh; l != nil; l = tl l) {
		pic := hd l;
		isbg := member(pic.url, bgs);
		if(isbg && pic.img == nil && pic.svg == nil && member(pic.url, drawingneeds(p)))
			return 0;	# an SVG element's mask that cannot be had: none (bad-mask-image-svg-2)
		if(isbg && islistimage(p, pic.url))
			return 0;
		shown := 0;
		for(bl := boxes; bl != nil; bl = tl bl) {
			b := hd bl;
			if(b.url != pic.url)
				continue;
			shown = 1;
			if(pic.img == nil && pic.svg == nil) {
				if(b.node > 0 && p.doc.attr(b.node, "alt") != nil)
					return 0;	# it will not be shown: its alt text is, in lines
				continue;
			}
			st := b.st;
			if(!fixedlen(st.width) || !fixedlen(st.height) || st.imgorient == 1)
				return 0;
			# a flex or grid item's automatic minimum is the picture's
			# size (image-items-flake-001)
			if(b.parent != nil && (b.parent.kind == Layout->Kflex || b.parent.kind == Layout->Kgrid) &&
			   (st.minwidth.kind == Style->Lauto || st.minheight.kind == Style->Lauto))
				return 0;
			if(st.minwidth.kind != Style->Lauto && !fixedlen(st.minwidth) ||
			   st.minheight.kind != Style->Lauto && !fixedlen(st.minheight))
				return 0;
			# (a max-width: min-content is the picture's
			# (image-min-max-content-intrinsic-size-change-003))
			if(st.maxwidth.kind != Style->Lnone && !fixedlen(st.maxwidth) ||
			   st.maxheight.kind != Style->Lnone && !fixedlen(st.maxheight))
				return 0;
		}
		# no replaced box shows it and it is no background: an <img>
		# laid out before its picture came (as its alt text, or
		# nothing), which the picture's size changes (WPT's
		# intrinsic-size-009: an image in a flex item, 100% of it)
		if(!shown && !isbg)
			return 0;
	}
	du := drawingneeds(p);
	for(l = fresh; l != nil; l = tl l)
		if(member((hd l).url, du))
			return 0;	# drawings are made again
	applypics(p, p.root);
	fitimages(p, p.root);
	p.undrawn = 1;
	bgpage = nil;	# its background images, again with the new ones
	usebg(p);
	return 1;
}

# a length with no percentage in it: Lpx is px plus pct% of the basis,
# so width: 100% is Lpx too, and sized by the picture's box (WPT's
# intrinsic-size-009: placed with no relayout, the image kept its size)
fixedlen(l: Style->Len): int
{
	return l.kind == Style->Lpx && l.pct == 0.0;
}

# whether url is some element's list-style-image
islistimage(p: ref Pg, url: string): int
{
	c := p.computed;
	for(i := 0; i < len c.st; i++)
		if(c.st[i] != nil && c.st[i].listimage != nil && layout->listurl(c.st[i]) == url || layout->shapeurl(c.st[i]) == url ||
		   c.before != nil && c.before[i] != nil && c.before[i].listimage != nil && layout->listurl(c.before[i]) == url ||
		   c.marker != nil && c.marker[i] != nil && c.marker[i].cset & 4 && layout->listurl(c.marker[i]) == url)
			return 1;
	return 0;
}

Pg.frames(p: self ref Pg)
{
	loadframes(p, 0);
}

picof(p: ref Pg, url: string): ref Pic
{
	for(l := p.pics; l != nil; l = tl l)
		if((hd l).url == url)
			return hd l;
	return nil;
}

# An image fetched, decoded; or why not.
picture(url: string, data: array of byte, ctype, err: string): ref Pic
{
	return picturefor(url, data, ctype, err, 0, 0);
}

picturefor(url: string, data: array of byte, ctype, err: string, minw, minh: int): ref Pic
{
	if(err != nil)
		return ref Pic(url, nil, nil, err, nil, 0, 0, nil, nil, nil, nil, nil, 0, 0, 0);
	src: array of byte;
	if(len data < Maxownsvg && (issvg(data, ctype, url) || isxml(lower(ctype))))
		src = data;
	if(len data < Maxownsvg && issvg(data, ctype, url)) {
		for(k := 0; k < len url; k++)
			if(url[k] == '#') {
				data = svgfragment(data, unpct(url[k+1:]));
				break;
			}
		data = svgown(linkparams(data));
	}
	dlk <-= 1;
	{
		pic := picture1(url, data, ctype, minw, minh);
		<-dlk;
		pic.src = src;
		return pic;
	} exception e {
	"*" =>
		<-dlk;
		raise e;
	}
}

# An SVG image as its URL's fragment has it seen (SVG 2 §16.3): by
# svgView(...), or the <view> of that id, whose viewBox and
# preserveAspectRatio stand for the svg's own
svgfragment(data: array of byte, frag: string): array of byte
{
	for(i := 0; i < len frag; i++)
		if(frag[i] == '&') {	# (a media fragment: &t=0)
			frag = frag[0:i];
			break;
		}
	if(frag == nil)
		return data;
	(vb, par, tf) := ("", "", "");
	s := string data;
	if(prefix(frag, "svgView(")) {
		(t, nil) := argsof(frag[8:]);
		while(t != "") {
			for(i = 0; i < len t && t[i] != '('; i++)
				;
			if(i == len t)
				return data;
			nm := squash(t[0:i]);
			a: string;
			(a, t) = argsof(t[i+1:]);
			case nm {
			"viewBox" =>	vb = a;
			"preserveAspectRatio" =>	par = a;
			"transform" =>	tf = a;
			"viewTarget" or "zoomAndPan" =>	;
			* =>	return data;
			}
			for(i = 0; i < len t && (t[i] == ';' || t[i] == ' '); i++)
				;
			t = t[i:];
		}
	} else {
		if(index(s, "<view") < 0)
			return data;
		d := html->parsexml(data, "utf-8", SVGSELF);
		n := 1;
		for(; n != 0; n = preorder(d, n))
			if(d.nodes[n].ns == Dom->SVG && d.nodes[n].name == "view" && d.attr(n, "id") == frag)
				break;
		if(n == 0)
			return data;
		(vb, par) = (d.attr(n, "viewBox"), d.attr(n, "preserveAspectRatio"));
	}
	if(vb != "") {
		# four numbers, the size none below zero
		v := "";
		for(i = 0; i < len vb; i++)
			if(vb[i] == ',')
				v[len v] = ' ';
			else
				v[len v] = vb[i];
		(k, l) := sys->tokenize(v, " \t\r\n");
		if(k != 4 || real hd tl tl l < 0.0 || real hd tl tl tl l < 0.0)
			vb = "";
		else
			vb = v;
	}
	(b, e) := layout->svgroot(s);
	if(b < 0)
		return data;
	tag := s[b+4:e];
	if(vb != "") {
		(tag, nil) = layout->dropattr(tag, "viewBox");
		tag = " viewBox=\"" + xmlesc(vb) + "\"" + tag;
	}
	if(par != "") {
		(tag, nil) = layout->dropattr(tag, "preserveAspectRatio");
		tag = " preserveAspectRatio=\"" + xmlesc(par) + "\"" + tag;
	}
	s = s[0:b+4] + tag + s[e:];
	if(tf != "" && (e = b + 4 + len tag) < len s && s[e] == '>') {
		for(k := len s - 6; k > e && s[k:k+6] != "</svg>"; k--)
			;
		if(k > e)
			s = s[0:e+1] + "<g transform=\"" + xmlesc(tf) + "\">" + s[e+1:k] + "</g>" + s[k:];
	}
	return array of byte s;
}

# s to the bracket that closes one already opened, and what follows it
argsof(s: string): (string, string)
{
	deep := 1;
	for(i := 0; i < len s; i++)
		if(s[i] == '(')
			deep++;
		else if(s[i] == ')' && --deep == 0)
			return (s[0:i], s[i+1:]);
	return (s, "");
}

# %xx, as the bytes of UTF-8 they are
unpct(s: string): string
{
	if(index(s, "%") < 0)
		return s;
	b := array of byte s;
	n := 0;
	for(i := 0; i < len b; i++)
		if(b[i] == byte '%' && i+2 < len b && hexdigit(int b[i+1]) >= 0 && hexdigit(int b[i+2]) >= 0) {
			b[n++] = byte (hexdigit(int b[i+1])*16 + hexdigit(int b[i+2]));
			i += 2;
		} else
			b[n++] = b[i];
	return string b[0:n];
}

hexdigit(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	c |= 16r20;
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	return -1;
}

# An SVG image with text or a foreignObject in it, drawn as an svg in a
# page is: a document of its own is made of it, styled and set in the
# page's fonts, and written with its text as paths and what is foreign
# as pictures.  It may fetch nothing (SVG 2 §2.7.1, an image is
# isolated): only the data: addresses in it.
Maxownsvg: con 1024*1024;
SVGSELF: con "data:image/svg+xml,self";

svgown(data: array of byte): array of byte
{
	s := string data;
	if(index(s, "<foreignObject") < 0 && index(s, "<text") < 0 && index(s, "<animate") < 0 && index(s, "<set") < 0)
		return data;
	r := "";
	sub: ref Pg;
	{
		(iw, ih, nil, nil, nil) := layout->svgintrinsic(data);
		if(iw <= 0)
			iw = 300;
		if(ih <= 0)
			ih = 150;
		sub = document1(data, "application/xml;charset=utf-8", SVGSELF, iw, ih, nil, nil, (nil, nil, nil));
		if((urls := sub.wanted()) != nil) {
			pics: list of ref Pic;
			for(got := fetchall(SVGSELF, urls, ACCEPTIMAGE); got != nil; got = tl got)
				pics = picture((hd got).url, (hd got).data, (hd got).ctype, (hd got).err) :: pics;
			sub.install(pics);
		}
		plockp(sub);
		{
			d := sub.doc;
			n := d.root();
			if(n != 0 && d.nodes[n].ns == Dom->SVG && d.nodes[n].name == "svg") {
				(ocur, oview) := (curpg, svgview);
				curpg = sub;
				svgview = viewport(d, n, real iw, real ih);
				usebg(sub);
				r = xmlnode(d, sub.computed, n, nil);
				(curpg, svgview) = (ocur, oview);
			}
		} exception {
		"*" =>
			r = "";
		}
		pdone(sub);
	} exception {
	"*" =>
		;
	}
	if(sub != nil)
		sub.close();
	if(r == "")
		return data;
	return array of byte r;
}

picture1(url: string, data: array of byte, ctype: string, minw, minh: int): ref Pic
{
	sw := 0;
	if(display != nil)
		sw = display.image.r.dx();
	# no smaller than its box, where the layout gives it one (fitimages
	# decodes it again should it be shown larger), else the screen's
	# width: a photograph shown as a thumbnail is decoded at a fraction
	(dw, dh) := (sw, 0);
	if(minw > 0 || minh > 0) {
		(dw, dh) = (minw, minh);
		if(sw > 0 && dw > sw)
			dw = sw;
	}
	(img, raw, nw, nh) := decodeimage3(data, ctype, url, dw, dh);
	# one that moves: its first frame, on its own canvas
	anim: ref Animimage->Anim;
	if(animimage != nil && raw == nil && (anim = animimage->open(data, stillpicture)) != nil) {
		if((f := anim.image(0)) != nil)
			(img, nw, nh) = (f, anim.w, anim.h);
		else
			anim = nil;
	}
	now := sys->millisec();
	if(img == nil && issvg(data, ctype, url)) {
		# a width or height of 0 is a size to lay out by, but no
		# picture: drawn at a pixel in place of the 0 (its box's size
		# is the SVG's own: svgdims)
		(iw, ih, nil, nil, nil) := layout->svgintrinsic(data);
		if(iw == 0 || ih == 0) {
			if(iw <= 0)
				iw = 1;
			if(ih <= 0)
				ih = 1;
			img = decodeimage(layout->svgresize(data, iw, ih), "image/svg+xml", nil);
		}
	}
	if(img == nil)
		return ref Pic(url, nil, nil, "cannot decode " + ctype, nil, 0, 0, nil, ctype, nil, nil, nil, 0, 0, 0);
	if(issvg(data, ctype, url))
		return ref Pic(url, img, data, nil, raw, img.r.dx(), img.r.dy(), nil, nil, nil, nil, nil, 0, 0, 0);
	# no wider than the screen, from the start: pictures wait to be laid
	# out in batches, several decoding at once, and GitHub's held 100M at
	# full size.  Layout cuts each to its size (fitimages), and decodes it
	# again in the rare case it is shown wider.
	if(raw == nil && sw > 0 && img.r.dx() > sw)
		if((small := layout->scaleimage(img, sw, (nh*sw + nw-1)/nw)) != nil)
			img = small;
	return ref Pic(url, img, nil, nil, raw, nw, nh, data, ctype, nil, nil, anim, 0, now, now);
}

# a frame's own picture, for animimage
stillpicture(data: array of byte): ref Image
{
	return decodeimage0(data, nil, "");
}

Pg.moves(p: self ref Pg): int
{
	for(l := p.pics; l != nil; l = tl l)
		if((hd l).anim != nil && (hd l).anim.ms == 0 && (hd l).img != nil)
			return 1;
	return 0;
}

Pg.moving(p: self ref Pg): list of int
{
	l: list of int;
	plock();
	{
		bgs: list of string;
		boxes: list of ref Box;
		for(pl := p.pics; pl != nil; pl = tl pl) {
			pic := hd pl;
			if(pic.anim == nil || pic.img == nil)
				continue;
			if(boxes == nil && p.root != nil) {
				curdoc = p.doc;
				boxes = replacedboxes(p.root, nil);
				bgs = bgurls(p);
			}
			for(bl := boxes; bl != nil; bl = tl bl)
				if((hd bl).url == pic.url && (hd bl).node > 0)
					l = (hd bl).node :: l;
			if(member(pic.url, bgs))
				l = 0 :: l;
		}
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return l;
}

# One that runs for ever and was out of view goes on from where it was
# left: what it would have shown meanwhile is not made to be passed over
UNSEEN: con 1000;

Pg.animate(p: self ref Pg, on: list of int, now: int): (list of int, int)
{
	moved: list of int;
	wait := -1;
	plock();
	{
		curdoc = p.doc;
		boxes: list of ref Box;
		if(p.root != nil)
			boxes = replacedboxes(p.root, nil);
		for(pl := p.pics; pl != nil; pl = tl pl) {
			pic := hd pl;
			if(pic.anim == nil || pic.img == nil)
				continue;
			shows: list of ref Box;
			for(bl := boxes; bl != nil; bl = tl bl)
				if((hd bl).url == pic.url && memberi((hd bl).node, on))
					shows = hd bl :: shows;
			bg := memberi(0, on) && member(pic.url, bgurls(p));
			if(shows == nil && !bg)
				continue;
			if(pic.anim.plays == 0 && now - pic.seen > UNSEEN)
				pic.since += now - pic.seen;
			pic.seen = now;
			(i, left) := pic.anim.at(now - pic.since);
			if(left >= 0 && (wait < 0 || left < wait))
				wait = left;
			if(i == pic.frame)
				continue;
			old := pic.img;
			img := pic.anim.image(i);
			if(img != nil && (img.r.dx() != old.r.dx() || img.r.dy() != old.r.dy()))
				img = layout->scaleimage(img, old.r.dx(), old.r.dy());
			if(img == nil)
				continue;
			pic.frame = i;
			pic.img = img;
			layout->unscale(old);
			for(bl = boxes; bl != nil; bl = tl bl)
				if((hd bl).img == old && (hd bl).url == pic.url) {
					(hd bl).img = img;
					moved = (hd bl).node :: moved;
				}
			if(bgpage == p)
				layout->setbgimage(pic.url, img);
			if(bg)
				moved = 0 :: moved;
		}
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return (moved, wait);
}

memberi(n: int, l: list of int): int
{
	for(; l != nil; l = tl l)
		if(hd l == n)
			return 1;
	return 0;
}

# ---- nested documents ----
#
# An <iframe>, and an <object> whose data is a document, shows another
# page: the same pipeline run again at the frame's content size, and
# the result painted into an image the frame's box shows as a replaced
# element would.  A picture of the page, for now: no scrolling or
# clicking inside it.  Frames nest to FRAMEDEPTH, and a page does not
# frame itself.

blendnames := array[] of {
	"normal", "multiply", "screen", "overlay", "darken", "lighten", "color-dodge", "color-burn",
	"hard-light", "soft-light", "difference", "exclusion", "hue", "saturation", "color", "luminosity", "plus-lighter",
};

FRAMEDEPTH: con 3;
framedepth := 0;
framing: list of string;	# the URLs of the pages being framed, innermost first

# asrealm: as the page's scripts, whose name space has no other site's
# pages in it: those are left for the browser to load (browser.b's Changed)
loadframes(p: ref Pg, asrealm: int)
{
	if(p.closed)
		return;
	for(pass := 0; pass < 3 && loadframes1(p, asrealm); pass++) {
		# a frame sized by its document changed size: lay the page
		# out again, and show the frames at their new sizes
		plockp(p);
		{
			rebuild(p);
		} exception e {
		"*" =>
			pdone(p);
			raise e;
		}
		pdone(p);
	}
}

# Load the frames the page shows; whether a frame sized by its document
# (frame-sizing) has to change size.
loadframes1(p: ref Pg, asrealm: int): int
{
	if(framedepth >= FRAMEDEPTH)
		return 0;
	resize := 0;
	for(l := frameboxes(p, p.root, nil); l != nil; l = tl l) {
		b := hd l;
		if(p.live && (p.doc.nodes[b.node].tag != Dom->Tobject || p.doc.hasattr(b.node, "\u0000framed"))) {
			for(ll := p.stills; ll != nil && hd ll != b.node; ll = tl ll)
				;
			if(ll == nil)
				continue;	# (a page of its own)
		}
		w := b.w - b.bl - b.br - b.pl - b.pr;
		h := b.h - b.bt - b.bb - b.pt - b.pb;
		if(w <= 0 || h <= 0)
			continue;
		if(b.img != nil && b.img.r.dx() == w && b.img.r.dy() == h && ((pic := picof(p, b.url)) == nil || b.img != pic.img))
			continue;	# a relayout at the same size
		url := b.url;
		srcdoc := url == "about:srcdoc";
		if(asrealm && !srcdoc && !mayread(p.url, url))
			continue;
		b.alien = p.doc.nodes[b.node].tag == Dom->Tembed || foreign(p, b.node, url);
		if(!srcdoc && (framed(url) || unfrag(url) == unfrag(p.url)))
			continue;
		framedepth++;
		framing = p.url :: framing;
		(frameel, framepg) = (b.node, p);
		sub: ref Pg;
		ferr: string;
		{
			if(srcdoc) {
				# its addresses and its origin are the page's
				# (HTML §7.4.3; downloadable-font-in-iframe)
				sub = document(array of byte p.doc.attr(b.node, "srcdoc"), "text/html;charset=utf-8", p.url, w, h);
				images(sub);
			} else
				(sub, ferr) = requestfrom(p.url, url, "GET", nil, nil, w, h);
		} exception {
		"*" =>
			sub = nil;
		}
		if(sub == nil && ferr != nil && !prefix(url, "data:"))
			p.errors = url + ": " + ferr :: p.errors;
		framing = tl framing;
		(frameel, framepg) = (0, nil);
		framedepth--;
		# on no canvas, the page behind it showing, unless their colour
		# schemes differ (Color Adjustment 1 §2.4)
		img: ref Image;
		if(sub != nil && sub.root != nil && sub.root.st != nil && b.st != nil && sub.root.st.dark == b.st.dark) {
			img = display.newimage(Rect((0, 0), (w, h)), Draw->RGBA32, 0, Draw->Transparent);
			sub.inframe = 1;
		} else
			img = display.newimage(Rect((0, 0), (w, h)), Draw->RGB24, 0, Draw->White);
		if(img == nil) {
			closeframe(sub);
			continue;
		}
		if(sub != nil) {
			sub.paint(img, Point(0, framescroll(sub, url, h)));
			if(sub.root != nil && layout->alienin(sub.root))
				b.alien = 1;
		}
		b.img = img;	# (its natural size stays its own: Layout's)
		b.text = nil;
		if(b.st != nil && (b.st.framesizing & 3) == 2 && sizedframe(p, b.node, sub))
			resize = 1;
		closeframe(sub);
	}
	return resize;
}

# the frame element of the page whose document is being loaded
frameel := 0;
framepg: ref Pg;

# what element n of fp gives the document p of its frame: its margins
# (HTML §15.3.2), and its colour scheme as the one the user prefers
# (Color Adjustment 1 §2.2)
framegives(p, fp: ref Pg, n: int)
{
	p.doc.bodym = array[] of {fp.doc.attr(n, "marginwidth"), fp.doc.attr(n, "marginheight")};
	if(fp.computed != nil && n < len fp.computed.st && (st := fp.computed.st[n]) != nil)
		p.env.dark = st.dark;
}

# whether a frame element's sandbox lets no script run
noscripts(d: ref Dom->Doc, n: int): int
{
	return d.hasattr(n, "sandbox") && index(" " + lower(d.attr(n, "sandbox")) + " ", " allow-scripts ") < 0;
}

# whether what frame n of p shows is another origin's than p
foreign(p: ref Pg, n: int, url: string): int
{
	d := p.doc;
	if(d.hasattr(n, "sandbox") && index(" " + lower(d.attr(n, "sandbox")) + " ", " allow-same-origin ") < 0)
		return 1;
	if(prefix(url, "about:"))
		return 0;
	return site(url) != site(p.url);
}

# a URL's scheme, host and port
site(u: string): string
{
	i := index(u, "://");
	if(i < 0)
		return u;
	for(i += 3; i < len u && u[i] != '/' && u[i] != '?' && u[i] != '#'; i++)
		;
	return lower(u[0:i]);
}

# What of its server's own word a page is framed by: whether the pages at
# over (the nearest first) may show the one at url in a frame, by its
# Content-Security-Policy's frame-ancestors or, with none, its
# X-Frame-Options.  nil, or why not.  A site that says no is one that a
# page could have a person click in unawares.
unframed(header, url: string, over: list of string): string
{
	csps := hdrfields(header, "content-security-policy");
	said := 0;
	(nil, pl) := sys->tokenize(csps, ",");
	for(; pl != nil; pl = tl pl) {
		(nil, dl) := sys->tokenize(hd pl, ";");
		for(; dl != nil; dl = tl dl) {
			(nil, w) := sys->tokenize(hd dl, " \t");
			if(w == nil || lower(hd w) != "frame-ancestors")
				continue;
			said = 1;
			for(l := over; l != nil; l = tl l)
				if(!cspsource(tl w, hd l, url))
					return "the site allows no frame of it here (frame-ancestors)";
			break;	# (the first of a policy's)
		}
	}
	if(said)
		return nil;
	xfo := lower(hdrfields(header, "x-frame-options"));
	if(xfo == "")
		return nil;
	no := "the site allows no frame of it here (X-Frame-Options)";
	first := "";
	known := 0;
	n := 0;
	(nil, vl) := sys->tokenize(xfo, ",");
	for(; vl != nil; vl = tl vl) {
		v := squash(hd vl);
		if(v == "deny" || v == "sameorigin" || v == "allowall")
			known = 1;
		if(n == 0)
			first = v;
		if(n == 0 || v != first)
			n++;
	}
	if(n > 1) {	# more than one, not alike: refused if any is one there is (HTML 7.6)
		if(known)
			return no;
		return nil;
	}
	case first {
	"deny" =>
		return no;
	"sameorigin" =>
		for(l := over; l != nil; l = tl l)
			if(site(hd l) != site(url))
				return no;
	}
	return nil;
}

# whether a list of CSP's sources has the address of page at; own is
# whose policy it is
cspsource(l: list of string, at, own: string): int
{
	(as, ar) := splitscheme(site(at));
	(ss, nil) := splitscheme(own);
	for(; l != nil; l = tl l) {
		w := lower(hd l);
		case w {
		"'none'" =>
			;
		"'self'" =>
			if(site(at) == site(own))
				return 1;
		"*" =>
			if(as == "http" || as == "https" || as == "ws" || as == "wss" || as == ss)
				return 1;
		* =>
			if(w[len w - 1] == ':') {
				if(w[0:len w - 1] == as || w == "http:" && as == "https")
					return 1;
				continue;
			}
			if((i := index(w, "://")) >= 0) {
				if(w[0:i] != as && !(w[0:i] == "http" && as == "https"))
					continue;
				w = w[i + 3:];
			} else if(as != ss && !(ss == "http" && as == "https"))
				continue;
			for(i = 0; i < len w && w[i] != '/'; i++)
				;
			if(i < len w - 1)
				continue;	# (an ancestor is asked about by its origin, which has no path: one with a path is nobody's)
			w = w[0:i];
			(wh, wp) := hostport(w, ss);
			h := ar;
			while(len h > 0 && h[0] == '/')
				h = h[1:];
			(ah, ap) := hostport(h, as);
			if(wp != "*" && wp != ap && !(wp == "80" && ap == "443"))
				continue;
			if(wh == ah || len wh > 2 && wh[0:2] == "*." && len ah > len wh - 1 && ah[len ah - (len wh - 1):] == wh[1:])
				return 1;
		}
	}
	return 0;
}

# a host and its port, its scheme's own if it says none
hostport(s, scheme: string): (string, string)
{
	for(i := len s - 1; i >= 0 && s[i] != ':' && s[i] != ']'; i--)
		;
	if(i >= 0 && s[i] == ':')
		return (s[0:i], s[i + 1:]);
	if(scheme == "https" || scheme == "wss")
		return (s, "443");
	return (s, "80");
}

# whether a page at one of over was had safely and one at url is not
mixed(url: string, over: list of string): int
{
	if(!prefix(lower(url), "http:"))
		return 0;
	h := site(url);
	if(len h > 7)
		(h, nil) = hostport(h[7:], "http");
	if(h == "localhost" || h == "127.0.0.1" || h == "[::1]")	# (this machine: Secure Contexts 3.1)
		return 0;
	for(; over != nil; over = tl over)
		if(prefix(lower(hd over), "https:"))
			return 1;
	return 0;
}

# how far down a frame's page is scrolled to what its URL's #fragment names
framescroll(sub: ref Pg, url: string, h: int): int
{
	f := url[len unfrag(url):];
	if(len f < 2)
		return 0;
	y := 0;
	{
		y = max(0, sub.target(f[1:]));
	} exception {
	"*" =>
		;
	}
	if((m := sub.pageheight() - h) < y)
		y = m;
	if(y < 0)
		return 0;
	return y;
}

# A frame's page is a picture in its box once painted, and is closed as
# a page that is left is: dropped unclosed, its boxes and its document
# waited for the collector, a page's worth for every frame of every page
# shown and again each time the frames were sized (a session of pages
# with advertising's frames: 1 GB).
closeframe(sub: ref Pg)
{
	if(sub == nil)
		return;
	# (under no lock here; close takes plk)
	sub.close();
}

# frame-sizing: content-height (Sizing 4 §5.3): the frame's natural
# height is its document's, if the document agrees with a
# <meta name=responsive-embedded-sizing> in its head.  Kept among the
# page's objects (Layout->Osized), which the next build reads.  Whether
# the height recorded for the frame changed.
sizedframe(p: ref Pg, node: int, sub: ref Pg): int
{
	h := -1;
	if(sub != nil && embedsizing(p, sub))
		h = sub.pageheight();
	old := -1;
	rest: list of (int, int, string);
	for(l := p.objects; l != nil; l = tl l) {
		(n, kind, v) := hd l;
		if(n == node && kind == Layout->Osized)
			old = int v;
		else
			rest = hd l :: rest;
	}
	if(h == old)
		return 0;
	objs: list of (int, int, string);
	if(h >= 0)
		objs = (node, Layout->Osized, string h) :: nil;
	for(; rest != nil; rest = tl rest)
		objs = hd rest :: objs;
	p.objects = objs;
	return 1;
}

# a frame that is a page of its own (Browser's) has loaded
sizeframe(p: ref Pg, n: int, sub: ref Pg): int
{
	if(p.closed || !sizedframe(p, n, sub))
		return 0;
	plockp(p);
	{
		rebuild(p);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return 1;
}

# a <meta name="responsive-embedded-sizing"> among the head's children,
# whose allow-origins has the page it is framed by
embedsizing(p, sub: ref Pg): int
{
	d := sub.doc;
	if((head := d.find(1, Dom->Thead)) == 0)
		return 0;
	for(c := d.nodes[head].first; c != 0; c = d.nodes[c].next) {
		nd := d.nodes[c];
		if(nd.kind == Dom->Element && nd.ns == Dom->HTML && nd.tag == Dom->Tmeta &&
		   lower(d.attr(c, "name")) == "responsive-embedded-sizing") {
			(nil, w) := sys->tokenize(d.attr(c, "content"), " \t\r\n\u000c");
			if(w == nil || !prefix(hd w, "allow-origins="))
				return 0;
			w = (hd w)[len "allow-origins=":] :: tl w;
			if(hd w == "")
				w = tl w;
			return cspsource(w, p.url, sub.url);
		}
	}
	return 0;
}

framed(url: string): int
{
	for(l := framing; l != nil; l = tl l)
		if(unfrag(hd l) == unfrag(url))
			return 1;
	return 0;
}

unfrag(u: string): string
{
	for(i := 0; i < len u; i++)
		if(u[i] == '#')
			return u[0:i];
	return u;
}

# the boxes that show documents: <iframe>s, and <object>s whose data
# turned out to be one
frameboxes(p: ref Pg, b: ref Box, acc: list of ref Box): list of ref Box
{
	if(b.kind == Layout->Kreplaced && b.node != 0 && isframe(p, b))
		acc = b :: acc;
	for(l := layout->inner(b); l != nil; l = tl l)
		acc = frameboxes(p, hd l, acc);
	return acc;
}

isframe(p: ref Pg, b: ref Box): int
{
	nd := p.doc.nodes[b.node];
	if(nd.ns != Dom->HTML)
		return 0;
	if(nd.tag == Dom->Tiframe || nd.tag == Dom->Tframe)
		return b.url != nil;
	if(nd.tag == Dom->Tobject || nd.tag == Dom->Tembed)
		for(l := p.objects; l != nil; l = tl l) {
			(n, kind, u) := hd l;
			if(n == b.node && kind != Layout->Oimage) {
				b.url = u;
				return 1;
			}
		}
	return 0;
}

Pg.relayout(p: self ref Pg, width, height: int)
{
	if(width == p.width && height == p.height)
		return;
	p.width = width;
	p.height = height;
	p.env.width = width;
	p.env.height = height;
	p.update();
}

Pg.hover(p: self ref Pg, n: int): int
{
	if(n < 0 || n >= p.doc.n)
		n = 0;
	old := p.env.hover;
	if(old >= p.doc.n)
		old = 0;
	if(n == old)
		return 0;
	p.env.hover = n;
	l := style->hovered(p.doc, p.styles, p.env, old, n);
	for(ul := old :: n :: nil; ul != nil; ul = tl ul)
		if((u := hd ul) > 0 && p.doc.nodes[u].name == "use" && (t := usedby(p.doc, u)) != 0 && style->hovered(p.doc, p.styles, p.env, 0, t) != nil)
			l = u :: l;	# (what it draws may look otherwise)
	if(l == nil)
		return 0;
	for(; l != nil; l = tl l)
		dom->statechanged(p.doc, hd l);
	return 1;
}

# the element the page has take the focus as it loads (HTML �6.6.7):
# the first with autofocus that can, not in what is not shown yet
autofocus(d: ref Doc): int
{
	for(n := 1; n < d.n; n++) {
		nd := d.nodes[n];
		if(nd.kind != Dom->Element || nd.attrs == nil || nd.ns != Dom->HTML || !d.hasattr(n, "autofocus") || d.hasattr(n, "disabled"))
			continue;
		case nd.tag {
		Dom->Tinput or Dom->Tselect or Dom->Ttextarea or Dom->Tbutton =>
			;
		* =>
			if(!d.hasattr(n, "tabindex") && !d.hasattr(n, "contenteditable"))
				continue;
		}
		for(a := n; a > 1; a = d.nodes[a].parent)
			if(d.hasattr(a, "hidden") || d.hasattr(a, "popover") || d.hasattr(a, "inert") ||
			   d.nodes[a].tag == Dom->Tdialog && !d.hasattr(a, "open") || d.nodes[a].tag == Dom->Ttemplate)
				break;
		if(a == 1)
			return n;
	}
	return 0;
}

Pg.press(p: self ref Pg, n: int): int
{
	if(n < 0 || n >= p.doc.n)
		n = 0;
	old := p.env.active;
	if(old >= p.doc.n)
		old = 0;
	if(n == old)
		return 0;
	p.env.active = n;
	l := style->hovered(p.doc, p.styles, p.env, old, n);
	if(l == nil)
		return 0;
	for(; l != nil; l = tl l)
		dom->statechanged(p.doc, hd l);
	return 1;
}

# the texts a fragment directive names, found and to be highlighted
# (URL Fragment Text Directives §3): text=[prefix-,]start[,end][,-suffix],
# each percent-encoded, joined by &
textfragment(p: ref Pg, dir: string): int
{
	p.tts = nil;
	at: list of (int, int, int);
	pt := pagetext(p.doc, p.computed);
	for((nil, l) := sys->tokenize(dir, "&"); l != nil; l = tl l) {
		if(len hd l < 6 || (hd l)[0:5] != "text=")
			continue;
		(nil, a) := sys->tokenize((hd l)[5:], ",");
		pre, suf, start, end: string;
		x := "";
		if(a != nil)
			x = hd a;
		if(len a > 1 && x[len x - 1] == '-') {
			pre = foldtext(pctdecode(x[0:len x - 1]));
			a = tl a;
		}
		if(a == nil)
			continue;
		start = foldtext(pctdecode(hd a));
		a = tl a;
		if(a != nil && (hd a)[0] != '-') {
			end = foldtext(pctdecode(hd a));
			a = tl a;
		}
		if(a != nil && (hd a)[0] == '-')
			suf = foldtext(pctdecode((hd a)[1:]));
		(b, e) := findtext(pt.text, pre, start, end, suf);
		if(b < 0)
			continue;
		for(i := b; i < e; ) {
			(n, o) := pt.at[i];
			for(j := i; j < e && pt.at[j].t0 == n; j++)
				;
			if(n > 0)
				at = (n, o, pt.at[j-1].t1 + 1) :: at;
			i = j;
		}
	}
	if(at == nil)
		return -1;
	p.tts = array[len at] of (int, int, int);
	for(i := len at - 1; at != nil; at = tl at)
		p.tts[i--] = hd at;
	y := -1;
	rl: list of Rect;
	p.take();
	{
		if(p.root != nil)
			rl = layout->textrects(p.root, p.doc, p.tts[0:1]);
	} exception e {
	"*" =>
		p.give();
		raise e;
	}
	p.give();
	if(rl != nil) {
		r := hd rl;
		y = max(0, (r.min.y + r.max.y - p.env.height) / 2);	# in the middle of the view
	}
	return y;
}

# a page's text as it reads: its case folded, a space for each run of
# white space, a newline between blocks; and where each character is
Ptext: adt {
	text:	string;
	at:	array of (int, int);	# (text node, offset); node 0 between them
};

pagetext(d: ref Doc, c: ref Style->Computed): ref Ptext
{
	pt := ref Ptext("", array[1024] of (int, int));
	addtext(pt, d, c, d.root());
	pt.text = lower(pt.text);
	return pt;
}

ptadd(pt: ref Ptext, ch, n, o: int)
{
	k := len pt.text;
	if(k >= len pt.at) {
		a := array[2 * k] of (int, int);
		a[0:] = pt.at;
		pt.at = a;
	}
	pt.at[k] = (n, o);
	pt.text[k] = ch;
}

addtext(pt: ref Ptext, d: ref Doc, c: ref Style->Computed, n: int)
{
	if(n <= 0)
		return;
	nd := d.nodes[n];
	if(nd.kind == Dom->Text) {
		t := nd.text;
		for(i := 0; i < len t; i++) {
			ch := t[i];
			if(ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '\u00a0') {
				k := len pt.text;
				if(k > 0 && pt.text[k-1] != ' ' && pt.text[k-1] != '\n')
					ptadd(pt, ' ', n, i);
			} else
				ptadd(pt, ch, n, i);
		}
		return;
	}
	blk := 0;
	if(nd.kind == Dom->Element) {
		st: ref Style->St;
		if(c != nil && n < len c.st)
			st = c.st[n];
		if(st == nil || st.display == Style->Dnone)
			return;
		blk = st.display != Style->Dinline;
	}
	if(blk)
		ptbreak(pt);
	for(k := nd.first; k != 0; k = d.nodes[k].next)
		addtext(pt, d, c, k);
	if(blk)
		ptbreak(pt);
}

ptbreak(pt: ref Ptext)
{
	if((k := len pt.text) > 0 && pt.text[k-1] != '\n')
		ptadd(pt, '\n', 0, 0);
}

foldtext(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '\t' || c == '\n' || c == '\r' || c == '\u00a0')
			c = ' ';
		if(c != ' ' || len r > 0 && r[len r - 1] != ' ')
			r[len r] = c;
	}
	return lower(r);
}

# the first place t has start (to the end of end, if given) with pre
# before it and suf after, whole words all
max(a, b: int): int
{
	if(a > b)
		return a;
	return b;
}

findtext(t, pre, start, end, suf: string): (int, int)
{
	if(start == "")
		return (-1, -1);
	for(i := 0; (i = wordat(t, start, i)) >= 0; i++) {
		if(pre != "") {
			j := i;
			while(j > 0 && (t[j-1] == ' ' || t[j-1] == '\n'))
				j--;
			k := j - len pre;
			while(k >= 0 && pre[len pre - 1] == ' ')
				(pre, k) = (pre[0:len pre - 1], k + 1);
			if(k < 0 || t[k:k + len pre] != pre || k > 0 && wordc(t[k-1]) && wordc(t[k]))
				continue;
		}
		e := i + len start;
		if(end != "") {
			f := wordat(t, end, e);
			if(f < 0)
				return (-1, -1);
			e = f + len end;
		} else
			for(k := i; k < e; k++)
				if(t[k] == '\n')
					break;
		if(suf != "") {
			j := e;
			while(j < len t && (t[j] == ' ' || t[j] == '\n'))
				j++;
			if(j + len suf > len t || t[j:j + len suf] != suf || j + len suf < len t && wordc(t[j + len suf]) && wordc(t[j + len suf - 1]))
				continue;
		}
		return (i, e);
	}
	return (-1, -1);
}

wordc(c: int): int
{
	return c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c == '_' || c >= 16rC0 && c < 16r2000;
}

# where w is in t at or after i, as words
wordat(t, w: string, i: int): int
{
	n := len w;
	for(; i + n <= len t; i++)
		if(t[i] == w[0] && t[i:i+n] == w &&
		   (i == 0 || !wordc(t[i-1]) || !wordc(t[i])) && (i + n == len t || !wordc(t[i+n]) || !wordc(t[i+n-1])))
			return i;
	return -1;
}

Pg.target(p: self ref Pg, frag: string): int
{
	p.tts = nil;
	(fid, dir) := (frag, "");
	for(j := 0; j + 3 <= len frag; j++)
		if(frag[j:j+3] == ":~:") {
			(fid, dir) = (frag[0:j], frag[j:]);
			break;
		}
	if(dir != "") {
		if((ty := textfragment(p, dir[3:])) >= 0)
			return ty;
		if((frag = fid) == "")
			return 0;
	}
	# (as it is, then decoded: HTML 7.4.6.4)
	(raw, dec) := (frag, pctdecode(frag));
	# the empty fragment is the top of the page: an attribute that is
	# not there is nil too, and the first element with no id matched it
	if(frag == nil)
		return 0;
	d := p.doc;
	n := 0;
	for(frag = raw; n == 0; frag = dec) {
		named := 0;	# (an id before any name)
		for(i := 1; i < d.n && n == 0; i++) {
			nd := d.nodes[i];
			if(nd.kind != Dom->Element || !attached(d, i))
				continue;
			if(d.attr(i, "id") == frag)
				n = i;
			else if(named == 0 && nd.tag == Dom->Ta && d.attr(i, "name") == frag)
				named = i;
		}
		if(n == 0)
			n = named;
		if(frag == dec)
			break;
	}
	if(p.env.target != n) {
		# both restyled: a change of target alone restyled nothing
		# once the page had been laid out
		if(p.env.target > 0 && p.env.target < d.n)
			dom->statechanged(d, p.env.target);
		p.env.target = n;
		if(n != 0)
			dom->statechanged(d, n);
		p.update();
	}
	if(n == 0) {
		if(lower(dec) == "top")
			return 0;
		return -1;	# (nowhere: the view stays where it is)
	}
	for(l := p.boxes(n); l != nil; l = tl l) {
		# (less its scroll-margin and the root's scroll-padding: the
		# room pages leave for a header that stays at the top)
		(y, nil, nil, nil) := layout->scrollmargins(hd l);
		y = -y;
		if(p.computed != nil && (r := d.root()) > 0 && r < len p.computed.st) {
			(pt, nil, nil, nil) := layout->scrollpads(p.computed.st[r], p.width, p.env.height);
			y -= pt;
		}
		for(b := hd l; b != nil; b = b.parent)
			y += b.y;
		if(y < 0)
			y = 0;
		return y;
	}
	return 0;
}

# in the document, not detached (the parser discards a few nodes)
attached(d: ref Doc, n: int): int
{
	while(n > 1)
		n = d.nodes[n].parent;
	return n == 1;
}

Pg.update(p: self ref Pg)
{
	plockp(p);
	pt0 = sys->millisec();
	{
		styleagain(p);
		phase(sys->sprint("update: styles (%d nodes, %d sheets)", p.doc.n, len p.sheetlist));
		rebuild(p);
		phase("update: laid out");
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	loadframes(p, p.live && p.doc.scripted);
}

# a scroller was scrolled (a script's scrollTop): if that changes which
# scroll target is current or which of its buttons are enabled, the
# page is styled and laid out again
Pg.scrolled(p: self ref Pg)
{
	if(p.state == nil && p.asks == nil || p.root == nil)
		return;
	plockp(p);
	layout->snapping(!p.wheeling);	# (Browser's settle snaps it, once the wheel is still)
	{
		if(movetimes(p)) {
			styleagain(p);
			rebuild(p);
		}
		layout->setpins(p.pins);
		ns: array of int;
		if(p.state != nil)
			ns = statenow(p);
		if(ns != nil && !samestate(p, ns)) {
			p.state = ns;
			style->settimes(p.times);
			style->setcontainers(p.cqs);
			style->setstate(ns);
			p.computed = computeof(p);
			rebuild(p);
		}
	} exception e {
	"*" =>
		layout->snapping(1);
		pdone(p);
		raise e;
	}
	layout->snapping(1);
	pdone(p);
}

Pg.restyle(p: self ref Pg)
{
	plockp(p);
	{
		styleagain(p);
		if(style->containersasked() || p.cqs != nil) {
			# what it is by a container's size is by the layout
			# (one styled before and not again asks nothing: sibling-layout-dependency)
			style->setcqasked();
			rebuild(p);
		}
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
}

# n's style though it is in something not shown, where stylefor has none
Pg.cisautos(nil: self ref Pg): int
{
	return style->cisautos();
}

Pg.density(p: self ref Pg, n: int): real
{
	plockp(p);
	r := layout->imgdensity(p.doc, n);
	pdone(p);
	return r;
}
Pg.sized(p: self ref Pg): int
{
	plockp(p);
	r := style->containersasked();
	if(r)
		style->setcqasked();
	pdone(p);
	return r;
}
Pg.pseudoof(p: self ref Pg, n: int, which: string): ref Style->St
{
	return unshown1(p, n, which);
}
Pg.unshown(p: self ref Pg, n: int): ref Style->St
{
	return unshown1(p, n, nil);
}
unshown1(p: ref Pg, n: int, which: string): ref Style->St
{
	st: ref Style->St;
	plockp(p);
	{
		style->settimes(p.times);
		style->setcontainers(p.cqs);
		style->setstate(p.state);
		style->settimed(nil, nil, nil);
		if(which != nil)
			st = style->pseudoof(p.doc, p.styles, p.env, n, which);
		else
			st = style->unshown(p.doc, p.styles, p.env, n);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return st;
}

motion(): int
{
	return style->motion();
}

Pg.moved(p: self ref Pg): list of string
{
	plockp(p);
	l := style->moved(p.doc);
	pdone(p);
	return l;
}

Pg.timeline(p: self ref Pg, n: int, what, range: string): string
{
	r := "";
	plockp(p);
	{
		if(p.root != nil && p.computed != nil && n > 0 && n < len p.computed.st) {
			curdoc = p.doc;
			if((ask := style->timelineask(p.doc, n, p.computed.st[n], what, range)) != nil)
				r = layout->timelineof(p.root, ask, p.vx, p.vy);
		}
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return r;
}

Pg.refused(p: self ref Pg, n: int, what: string)
{
	plockp(p);
	style->refused(p.doc, n, what);
	pdone(p);
}

Pg.underlying(p: self ref Pg, n: int, pse, pn: string): string
{
	plockp(p);
	r := style->beneath(p.doc, n, pse, pn);
	pdone(p);
	return r;
}

Pg.smiltick(p: self ref Pg, now: real)
{
	plockp(p);
	{
		p.smilnow = now;
		animated(p, p.doc);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
}

Pg.lengthof(p: self ref Pg, n: int, v: string): string
{
	r := "";
	plockp(p);
	{
		st := St.new();
		root: ref Style->St;
		if((c := p.computed) != nil) {
			if(n < len c.st && c.st[n] != nil)
				st = c.st[n];
			if((rn := p.doc.root()) != 0 && rn < len c.st)
				root = c.st[rn];
		}
		if(p.root != nil && index(v, "cq") >= 0) {	# (of its containers: as they are laid out)
			sizes := array[p.doc.n] of {* => (-1, -1)};
			if(cqsizes(p.root, sizes))
				style->setcontainers(sizes);
		}
		style->cqfor(p.doc, n, p.computed);
		(ok, l, nil) := style->attrcalc(v, st, root, p.env);
		style->cqfor(nil, 0, nil);
		style->setcontainers(p.cqs);
		if(ok)
			r = string l;
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return r;
}

# a length of an attribute of n's in an svg (style(2)'s attrcalc), one
# of a container's size by the boxes as they are laid out
svgcalc(v: string, d: ref Doc, cs: ref Style->Computed, n: int): (int, real, real)
{
	cq := index(v, "cq") >= 0 && curpg != nil && curpg.doc == d;
	if(cq) {
		if(curpg.root != nil) {
			sizes := array[d.n] of {* => (-1, -1)};
			if(cqsizes(curpg.root, sizes))
				style->setcontainers(sizes);
		}
		style->cqfor(d, n, cs);
	}
	r := style->attrcalc(v, cs.st[n], rootst(d, cs), curenv());
	if(cq) {
		style->cqfor(nil, 0, nil);
		style->setcontainers(curpg.cqs);
	}
	return r;
}

# the same, of no percentage
svglength(v: string, d: ref Doc, cs: ref Style->Computed, n: int): (int, real)
{
	(ok, l, pct) := svgcalc(v, d, cs, n);
	if(!ok || pct != 0.0)
		return (0, 0.0);
	return (1, l);
}

# the size of image n of an svg: w and h, which its attributes and its
# style give, but where its style has one as auto, or as
# another word, what its picture is
# (SVG 2 §5.9 and Images 3 §5's default sizing)
svgimgsize(d: ref Doc, cs: ref Style->Computed, n: int, w, h: real): (real, real)
{
	if(curpg == nil || curpg.doc != d || n >= len cs.st || (st := cs.st[n]) == nil)
		return (w, h);
	aw := st.width.kind != Style->Lpx && st.width.kind != Style->Lcalc && (d.attr(n, "width") == nil || cssauto(n, "width"));
	ah := st.height.kind != Style->Lpx && st.height.kind != Style->Lcalc && (d.attr(n, "height") == nil || cssauto(n, "height"));
	if(!aw && !ah)
		return (w, h);
	(iw, ih, ratio) := (-1.0, -1.0, 0.0);
	svg: array of byte;
	u := imagehref(d, n);
	if(prefix(u, "data:")) {
		(data, ct, err) := dataurl(u[5:]);
		if(err == nil && issvg(data, ct, u))
			svg = data;
		else if(err == nil && (pic := picture(u, data, ct, nil)) != nil && pic.err == nil && pic.nh > 0)
			(iw, ih, ratio) = (real pic.nw, real pic.nh, real pic.nw / real pic.nh);
	} else if((pic := picof(curpg, u)) == nil || pic.err != nil)
		return (w, h);
	else if(pic.svg != nil)
		svg = pic.svg;
	else if(pic.nh > 0)
		(iw, ih, ratio) = (real pic.nw, real pic.nh, real pic.nw / real pic.nh);
	if(svg != nil) {
		(sw, sh, r, nil, nil) := layout->svgintrinsic(svg);
		(iw, ih, ratio) = (real sw, real sh, r);
	}
	if(aw && ah) {
		if(iw >= 0.0 && ih >= 0.0)
			return (iw, ih);
		if(iw >= 0.0) {
			if(ratio > 0.0)
				return (iw, iw / ratio);
			return (iw, 150.0);
		}
		if(ih >= 0.0) {
			if(ratio > 0.0)
				return (ih * ratio, ih);
			return (300.0, ih);
		}
		if(ratio > 2.0)
			return (300.0, 300.0 / ratio);
		if(ratio > 0.0)
			return (150.0 * ratio, 150.0);
		return (300.0, 150.0);
	}
	if(aw) {
		if(ratio > 0.0)
			return (h * ratio, h);
		if(iw >= 0.0)
			return (iw, h);
		return (300.0, h);
	}
	if(ratio > 0.0)
		return (w, w / ratio);
	if(ih >= 0.0)
		return (w, ih);
	return (w, 150.0);
}

# whether a style sheet has n's prop as auto, over its attribute
cssauto(n: int, prop: string): int
{
	(nm, v) := style->declared(curpg.doc, curpg.styles, curpg.env, n, "", prop :: nil, 0);
	if(nm == nil)
		return 0;
	case lower(v) {
	"auto" or "min-content" or "max-content" or "fit-content" or "stretch" =>
		return 1;
	}
	return 0;
}

Pg.pathabs(nil: self ref Pg, s: string): string
{
	if(!smilready())
		return s;
	return smil->pathabs(s);
}

Pg.smilvalue(p: self ref Pg, n: int, attr: string, now: real): (int, string)
{
	if(!p.doc.anims || !smilready())
		return (0, nil);
	return smil->valueat(p.doc, n, attr, now);
}

Pg.transformof(p: self ref Pg, n: int): string
{
	r := "";
	plockp(p);
	{
		if((c := p.computed) != nil && n < len c.st && c.st[n] != nil)
			r = style->transformtext(c.st[n]);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return r;
}

Pg.mixes(p: self ref Pg, prop, a, b: string): int
{
	r := 0;
	plockp(p);
	{
		r = style->mixes(prop, a, b);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return r;
}

Pg.declared(p: self ref Pg, n: int, pse: string, names: list of string, inh: int): (string, string)
{
	nm, v: string;
	plockp(p);
	{
		if(resheet(p))
			p.computed = nil;
		style->settimes(p.times);
		style->setcontainers(p.cqs);
		style->setstate(p.state);
		istimed(p);
		(nm, v) = style->declared(p.doc, p.styles, p.env, n, pse, names, inh);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return (nm, v);
}

Pg.custom(p: self ref Pg, st: ref Style->St, name: string, what: int): string
{
	r: string;
	plockp(p);
	{
		r = style->custom(p.styles, st, name, what);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return r;
}

animdoc: ref Doc;	# what stylefor last had its SVG animations' values for
animgen: int;

Pg.stylefor(p: self ref Pg, n: int): ref Style->St
{
	st: ref Style->St;
	plockp(p);
	{
		if(p.doc.shadows != nil && p.computed != nil) {
			# with shadow trees one element's style is the whole's
			# (style->element): the page's own brought up to date, as
			# its next update would, by restyling what changed
			styleagain(p);
			if(n > 0 && n < len p.computed.st)
				st = p.computed.st[n];
		} else {
			if(resheet(p))
				p.computed = nil;	# (the next styling is of the whole, with these sheets)
			if(p.doc != animdoc || p.doc.gen != animgen) {
				animated(p, p.doc);
				(animdoc, animgen) = (p.doc, p.doc.gen);
			}
			style->settimes(p.times);
			style->setcontainers(p.cqs);
			style->setstate(p.state);
			istimed(p);
			st = style->element(p.doc, p.styles, p.env, n);
			if(p.timed && st != nil) {
				if(len p.askedst > 500)
					p.askedst = nil;
				p.askedst = (n, st) :: p.askedst;
			}
		}
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return st;
}

# the texts p highlights, the uppermost last; target: what its address
# names too (which a script may not learn)
highlit(p: ref Pg, target: int): list of (string, array of (int, int, int))
{
	hl := p.hls;
	if((p.tts == nil || !target) && p.sel == nil)
		return hl;
	rl: list of (string, array of (int, int, int));
	for(; hl != nil; hl = tl hl)
		rl = hd hl :: rl;
	if(p.sel != nil)
		hl = ("selection", p.sel) :: nil;
	if(p.tts != nil && target)
		hl = ("target-text", p.tts) :: hl;
	for(; rl != nil; rl = tl rl)
		hl = hd rl :: hl;
	return hl;
}

Pg.paint(p: self ref Pg, dst: ref Image, scroll: Point)
{
	plockp(p);
	{
		if(p.undrawn && p.root != nil) {
			p.undrawn = 0;
			inlinesvg(p, p.root);
		}
		usebg(p);
		hl := highlit(p, 1);
		(ck, cr) := (0, Rect((0, 0), (0, 0)));
		cst: ref Style->St;
		(cn, co) := p.caret;
		if(cn > 0 && cn < p.doc.n && p.computed != nil) {
			ce := cn;
			if(p.doc.nodes[cn].kind == Dom->Text)
				ce = p.doc.nodes[cn].parent;
			if(ce > 0 && ce < len p.computed.st)
				cst = p.computed.st[ce];
			(ck, cr) = layout->caretat(p.root, p.doc, cst, cn, co);
			if(ck == 1) {
				cl := ("caret", array[] of {(cn, co, co + 1)}) :: nil;
				r2: list of (string, array of (int, int, int));
				for(; hl != nil; hl = tl hl)
					r2 = hd hl :: r2;
				for(hl = cl; r2 != nil; r2 = tl r2)
					hl = hd r2 :: hl;
			}
		}
		if(hl != nil)
			layout->setsel(p.root, p.doc, hl);
		drawn: list of (ref Box, ref Image);
		if(p.sel != nil)
			drawn = svgselect(p);
		layout->onnothing(p.inframe);
		clip := dst.r;
		if(!dst.clipr.eq(dst.r))
			(clip, nil) = dst.clipr.clip(dst.r);	# (only this much of it)
		layout->paint(p.root, dst, dst.r.min.sub(scroll), clip);
		layout->onnothing(0);
		if(p.root != nil && p.doc != nil && p.root.node == p.doc.root() && dst.r.dx() == p.width && dst.r.dy() == p.height)
			if(setting("scrollbars") == "on")
				layout->viewbars(p.root, p.computed, dst, scroll);
		for(; drawn != nil; drawn = tl drawn)
			(hd drawn).t0.img = (hd drawn).t1;
		if(ck == 2)
			layout->caretpaint(dst, cr.addpt(dst.r.min.sub(scroll)), cst);
		if(hl != nil)
			layout->setsel(nil, nil, nil);
	} exception e {
	"*" =>
		layout->onnothing(0);
		pdone(p);
		raise e;
	}
	pdone(p);
}

Pg.pageheight(p: self ref Pg): int
{
	plock();
	h: int;
	{
		layout->setenv(p.env);	# (this may be another instance's page: charonbatch's)
		h = layout->height(p.root);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return h;
}

# Layout's queries name the document they read (setdoc, a global of
# Layout's): asked without the lock, as Browser's links, clicks and
# boxes were, one set it to this page while the next page (or a frame)
# was being laid out under the lock, and that layout read the nodes of
# this page by its own numbers ("dereference of nil" in Dom's attr,
# raised in Layout, from the session's loader).
Pg.boxat(p: self ref Pg, pt: Point): int
{
	if(p.root == nil)
		return 0;
	plock();
	n := 0;
	{
		(n, nil) = layout->boxat(p.root, pt);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return n;
}

Pg.boxes(p: self ref Pg, n: int): list of ref Layout->Box
{
	if(p.root == nil)
		return nil;
	plock();
	l: list of ref Layout->Box;
	{
		l = layout->boxes(p.root, n);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return l;
}

Pg.pageleft(p: self ref Pg): int
{
	x := 0;
	p.take();
	{
		x = layout->leftof(p.root);
	} exception e {
	"*" =>
		p.give();
		raise e;
	}
	p.give();
	return x;
}

Pg.pagetop(p: self ref Pg): int
{
	y := 0;
	p.take();
	{
		y = layout->topof(p.root);
	} exception e {
	"*" =>
		p.give();
		raise e;
	}
	p.give();
	return y;
}

Pg.pagewidth(p: self ref Pg): (int, int)
{
	r := (0, 0);
	plock();
	{
		r = layout->width(p.root);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return r;
}

Pg.pinned(p: self ref Pg): int
{
	if(p.root == nil)
		return 0;
	plock();
	v := 0;
	{
		v = layout->pinned(p.root);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return v;
}

# a box's scrolling, asked and set by the page's scripts: both take the
# boxes shown stuck back to where they were laid out and put them again,
# which a layout or a paint beside them must not see
Pg.scrollof(p: self ref Pg, b: ref Layout->Box): (int, int, int, int, int, int)
{
	r := (0, 0, 0, 0, 0, 0);
	plock();
	{
		layout->boxes(p.root, 0);	# (its document the one read)
		r = layout->scrollof(b);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return r;
}

Pg.scrollto(p: self ref Pg, b: ref Layout->Box, x, y: int): (int, int)
{
	r := (-1, -1);
	plock();
	{
		layout->boxes(p.root, 0);
		r = layout->scrollto(b, x, y);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return r;
}

# <style> and <link rel=stylesheet>, in document order, then @imports.
# declarative shadow roots (HTML §4.12.3.1): a <template shadowrootmode>
# makes its parent a shadow host, its content the root (the mode kept as
# the root's attribute, for the page's script), and is gone
declarative(d: ref Dom->Doc)
{
	tpls: list of int;
	for(n := 1; n < d.n; n++) {
		nd := d.nodes[n];
		if(nd.kind == Dom->Element && nd.tag == Dom->Ttemplate && nd.ns == Dom->HTML && d.hasattr(n, "shadowrootmode"))
			tpls = n :: tpls;
	}
	# inner ones first: a template's content may hold another host's
	for(; tpls != nil; tpls = tl tpls) {
		t := hd tpls;
		mode := lower(d.attr(t, "shadowrootmode"));
		host := d.nodes[t].parent;
		if(mode != "open" && mode != "closed" || host == 0 || d.nodes[host].kind != Dom->Element || hosts(d, host) || !mayhost(d.nodes[host]))
			continue;
		for(e := d.nodes[t].prev; e != 0; e = d.nodes[e].prev)	# (the first of a host's is its)
			if(d.nodes[e].kind == Dom->Element && d.nodes[e].tag == Dom->Ttemplate && d.nodes[e].ns == Dom->HTML && ((m := lower(d.attr(e, "shadowrootmode"))) == "open" || m == "closed"))
				break;
		if(e != 0)
			continue;
		root := d.create(Dom->Document, "#document-fragment", Dom->HTML);
		if(d.hasattr(t, "shadowrootdelegatesfocus"))
			mode += " focus";
		if(d.hasattr(t, "shadowrootcustomelementregistry"))
			mode += " noreg";
		if(d.hasattr(t, "shadowrootclonable"))
			mode += " clone";
		if(d.hasattr(t, "shadowrootserializable"))
			mode += " serial";
		if(lower(d.attr(t, "shadowrootslotassignment")) == "manual")
{
			mode += " manual";
			d.setattr(root, "\u0000manual", "");
		}
		d.setattr(root, "mode", mode);
		if(d.hasattr(t, "shadowrootreferencetarget"))
			d.setattr(root, "\u0000reftarget", d.attr(t, "shadowrootreferencetarget"));
		while((c := d.nodes[t].first) != 0) {
			d.remove(c);
			d.append(root, c);
		}
		d.remove(t);
		d.attachshadow(host, root);
	}
}

# what may have a shadow tree (DOM 4.9, attachShadow)
mayhost(n: ref Dom->Node): int
{
	if(n.ns != Dom->HTML)
		return 0;
	case n.name {
	"article" or "aside" or "blockquote" or "body" or "div" or "footer" or "h1" or "h2" or "h3" or "h4" or "h5" or "h6" or
	"header" or "main" or "nav" or "p" or "section" or "span" =>
		return 1;
	}
	for(i := 0; i < len n.name; i++)
		if(n.name[i] == '-')
			return 1;
	return 0;
}

hosts(d: ref Dom->Doc, n: int): int
{
	for(l := d.shadows; l != nil; l = tl l)
		if((hd l).t0 == n)
			return 1;
	return 0;
}

loadsheets(p: ref Pg)
{
	a := sheetsof(p);
	applysheets(p, a);
	p.sheetlist = a;
	p.sheetkey = sheetkeyof(p);
}

# all that sheetsof's answer comes of: while it is the same, the document
# need not be walked for its sheets again (at each style a script reads)
sheetkeyof(p: ref Pg): string
{
	(d, e) := (p.doc, p.env);
	if(e == nil)
		return sys->sprint("%d %d %s", d.seed, d.sheets, d.url);
	return sys->sprint("%d %d %d %d %g %d %d %d %s", d.seed, d.sheets, e.width, e.height, e.dpr, e.dark, e.print, e.scripting, d.url);
}

# the sheets again, if the document's are not those last read: a script
# added, removed or rewrote a <style>, or linked a sheet (CSS-in-JS does
# it all the time).  Under plk.
# the page's sheets as its document now has them; whether they changed
resheet(p: ref Pg): int
{
	if(!p.doc.scripted)	# (one its scripts put in, they say: csp.js)
		csp->metas(p.doc, p.url);
	key := sheetkeyof(p);
	if(p.sheetlist != nil && key == p.sheetkey) {
		shadowsheets(p);
		return 0;
	}
	a := sheetsof(p);
	p.sheetkey = key;
	if(samesheets(a, p.sheetlist)) {
		shadowsheets(p);
		return 0;
	}
	p.styles = Styles.new();
	applysheets(p, a);
	p.sheetlist = a;
	loadfonts(p, 1);
	return 1;
}

# the document's styles after a script's changes: only what changed
# (style->restyle), unless the sheets did
pseudoname(k: int): string
{
	if(k == 0)
		return "before";
	return "after";
}

smilready(): int
{
	if(smil == nil) {
		s := load Smil Smil->PATH;
		if(s == nil)
			return 0;
		s->init(css, style, shape);
		smil = s;
	}
	return 1;
}

# d's attributes as its SVG animations have them at the moment drawn
animated(p: ref Pg, d: ref Doc)
{
	if(!d.anims || !smilready())
		return;
	(now, settled) := style->moment();
	if(p.smilnow > 0.0)
		(now, settled) = (p.smilnow, 0);
	smil->apply(d, now, settled);
}

# its scripts keep its animations' times: the styles before these are what changes begin from
istimed(p: ref Pg)
{
	if(p.timed)
		style->settimed(p.doc, p.styled, p.askedst);
	else
		style->settimed(nil, nil, nil);
}

# its scripts begin: styled until now with nobody to run what its
# @starting-style rules begin, if it has any it is styled afresh
Pg.starts(p: self ref Pg): int
{
	if(p.styled == nil || !style->starting())
		return 0;
	p.styled = nil;
	return 1;
}

computeof(p: ref Pg): ref Style->Computed
{
	istimed(p);
	p.styled = style->compute(p.doc, p.styles, p.env);
	p.askedst = nil;
	if(!p.timed && style->playing())
		p.animated = 1;
	return p.styled;
}

styleagain(p: ref Pg)
{
	animated(p, p.doc);
	style->settimes(p.times);
	style->setcontainers(p.cqs);
	style->setstate(p.state);
	if(resheet(p) || p.computed == nil)
		p.computed = computeof(p);
	else {
		istimed(p);
		p.computed = style->restyle(p.doc, p.styles, p.env, p.computed);
		p.styled = p.computed;
		p.askedst = nil;
		if(stylecheck) {
			# a test's: the whole computed again, element by element
			style->settimes(p.times);
			style->setcontainers(p.cqs);
			style->setstate(p.state);
			style->settimed(nil, nil, nil);
			c := style->compute(p.doc, p.styles, p.env);
			bad := 0;
			first := 0;
			for(i := 1; i < p.doc.n; i++) {
				(a, b) := (c.st[i], p.computed.st[i]);
				if(a == nil && b == nil)
					continue;
				if(a == nil || b == nil || style->dump(a) != style->dump(b)) {
					if(bad++ == 0) {
						first = i;
						da, db: string;
						if(a != nil) da = style->dump(a);
						if(b != nil) db = style->dump(b);
						(nil, la) := sys->tokenize(da, "\n");
						(nil, lb) := sys->tokenize(db, "\n");
						while(la != nil && lb != nil && hd la == hd lb) {
							la = tl la;
							lb = tl lb;
						}
						wa, wb: string;
						if(la != nil) wa = hd la;
						if(lb != nil) wb = hd lb;
						sys->fprint(sys->fildes(2), "page: restyle differs at %d <%s class=%q>: whole %q, restyled %q\n",
							i, p.doc.nodes[i].name, p.doc.attr(i, "class"), wa, wb);
					}
				}
			}
			# and their ::before and ::after
			pbad := 0;
			for(i = 1; i < p.doc.n; i++)
				for(k := 0; k < 2; k++) {
					a, b: ref Style->St;
					if(k == 0) {
						if(c.before != nil && i < len c.before) a = c.before[i];
						if(p.computed.before != nil && i < len p.computed.before) b = p.computed.before[i];
					} else {
						if(c.after != nil && i < len c.after) a = c.after[i];
						if(p.computed.after != nil && i < len p.computed.after) b = p.computed.after[i];
					}
					if((a == nil) != (b == nil) || a != nil && style->dump(a) != style->dump(b)) {
						if(pbad++ == 0)
							sys->fprint(sys->fildes(2), "page: restyle differs at %d <%s>::%s: whole %d, restyled %d\n",
								i, p.doc.nodes[i].name, pseudoname(k), a != nil, b != nil);
					}
				}
			sys->fprint(sys->fildes(2), "page: restyle checked: %d of %d differ (first %d), %d pseudo-elements\n", bad, p.doc.n, first, pbad);
			p.computed = c;
		}
	}
}

samesheets(a, b: array of (string, string, string, int)): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i].t0 != b[i].t0 || a[i].t1 != b[i].t1 || a[i].t2 != b[i].t2 || a[i].t3 != b[i].t3)
			return 0;
	return 1;
}

# what the sheet t in element n is for beyond its text: the element an
# @scope with no root of its own takes, so that one moved is read again
scopeat(d: ref Doc, n: int, t: string): string
{
	if(index(t, "@scope") < 0)
		return nil;
	return string d.nodes[n].parent;
}

# whether a type attribute says CSS, or nothing (HTML §4.2.6, §4.6.7.17):
# ASCII letters of either case, and no others; a link's may have parameters
csstype(t: string, link: int): int
{
	if(link)
		t = mediatype(t);
	if(t == "")
		return 1;
	for(i := 0; i < len t; i++)
		if(t[i] >= 16r80)
			return 0;
	return lower(t) == "text/css";
}

# the document's sheets in document order: (inline text, nil, nil, its
# element) or (nil, url, the link's charset attribute, its element); a shadow tree's are its own
# (Style->compute reads them)
sheetsof(p: ref Pg): array of (string, string, string, int)
{
	d := p.doc;
	pref := d.attr(1, "\u0000preferred");	# the title whose sheets apply (kept as the first was put in: dom.js)
	inset: int;
	sheets: list of (string, string, string, int);
	# in tree order, not the order the nodes were made in: a sheet a
	# script put before another comes before it (cascade-import-dynamic-001)
	for(n := 1; n != 0; n = preorder(d, n)) {
		nd := d.nodes[n];
		if(nd.kind != Dom->Element)
			continue;
		if(nd.ns == Dom->SVG && nd.name == "style") {
			# an svg's <style> is the document's as any is (SVG 2 §6.2; scope-implicit-003)
			if(indoc(d, n) && style->mediamatch(css->tokenize(d.attr(n, "media")), p.env)) {
				t := d.textof(n);
				if(d.policies == nil || csp->inline(d, "style-src-elem", n, t)) {
					if(d.hasattr(n, "\u0000css"))	# (as a script has made it: cssrules.js)
						t = d.attr(n, "\u0000css");
					sheets = (t, nil, scopeat(d, n, t), n) :: sheets;
				}
			}
			continue;
		}
		if(nd.ns != Dom->HTML)
			continue;
		case nd.tag {
		Dom->Tstyle =>
			# (disabled as its script sets it, the attribute dom.js keeps: table-anonymous-objects-015)
			if(!indoc(d, n) || !csstype(d.attr(n, "type"), 0))
				continue;
			(pref, inset) = preferred(d, n, pref);
			if(!inset || d.hasattr(n, "\u0000off") || !style->mediamatch(css->tokenize(d.attr(n, "media")), p.env))
				continue;
			t := d.textof(n);
			if(d.policies != nil && !csp->inline(d, "style-src-elem", n, t))
				continue;
			if(d.hasattr(n, "\u0000css"))
				t = d.attr(n, "\u0000css");
			sheets = (t, nil, scopeat(d, n, t), n) :: sheets;
		Dom->Tlink =>
			rel := " " + lower(d.attr(n, "rel")) + " ";
			onload := d.attr(n, "onload");
			# loadCSS's idioms, a sheet loaded without holding up the
			# page: <link rel=preload as=style onload="this.rel=
			# 'stylesheet'"> and <link rel=stylesheet media=print
			# onload="this.media='all'">, taken as their onload makes
			# them whether or not it runs (Smashing Magazine's main.css)
			if(index(rel, " preload ") >= 0 && lower(d.attr(n, "as")) == "style" && lower(assigned(onload, "rel")) == "stylesheet")
				rel = " stylesheet ";
			if(index(rel, " stylesheet ") < 0 || index(rel, " alternate ") >= 0 && !d.hasattr(n, "\0enabled"))
				continue;
			if(d.hasattr(n, "disabled") || !indoc(d, n) || !csstype(d.attr(n, "type"), 1))
				continue;
			if(index(rel, " alternate ") < 0) {
				(pref, inset) = preferred(d, n, pref);
				if(!inset)
					continue;
			}
			if(d.hasattr(n, "\u0000off"))
				continue;
			media := d.attr(n, "media");
			if((m := assigned(onload, "media")) != nil)
				media = m;
			if(!style->mediamatch(css->tokenize(media), p.env))
				continue;
			href := d.attr(n, "href");
			if(href == nil)
				continue;
			if(d.hasattr(n, "\u0000css")) {	# (as its rules are now: cssrules.js)
				t := d.attr(n, "\u0000css");
				sheets = (t, nil, scopeat(d, n, t), n) :: sheets;
				continue;
			}
			href = d.encquery(style->resolveurl(d.url, href));
			if(d.policies != nil && !csp->url(d, "style-src-elem", n, href, 0))
				continue;
			sheets = (nil, href, d.attr(n, "charset"), n) :: sheets;
		}
	}
	# the document's adopted sheets, after its own
	ad := d.adoptedof(1);
	for(k := 0; k < len ad; k++)
		sheets = (ad[k], nil, nil, 0) :: sheets;
	a := array[len sheets] of (string, string, string, int);
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd sheets;
		sheets = tl sheets;
	}
	return a;
}

# whether the sheet of n, in the document's order, is of the set that
# applies, which is the first's that has a title, pref (CSSOM 6.2.1: the
# preferred CSS style sheet set), or one a script has enabled
preferred(d: ref Doc, n: int, pref: string): (string, int)
{
	t := d.attr(n, "title");
	if(t == nil)
		return (pref, 1);
	if(pref == nil)
		pref = t;
	return (pref, t == pref || d.hasattr(n, "\u0000enabled"));
}

# the quoted value a script assigns to this.name (or name) in js, nil
# for none: "this.media='all'" gives all
assigned(js, name: string): string
{
	for(i := index(js, name); i >= 0 && i < len js; ) {
		j := i + len name;
		if(i > 0 && (isalnum(js[i-1]) || js[i-1] == '_' || js[i-1] == '-')) {
			i = nextindex(js, name, j);
			continue;
		}
		while(j < len js && (js[j] == ' ' || js[j] == '\t'))
			j++;
		if(j < len js && js[j] == '=' && (j + 1 >= len js || js[j+1] != '=')) {
			j++;
			while(j < len js && (js[j] == ' ' || js[j] == '\t'))
				j++;
			if(j < len js && (js[j] == '\'' || js[j] == '"')) {
				q := js[j];
				for(e := j + 1; e < len js; e++)
					if(js[e] == q)
						return js[j+1:e];
			}
		}
		i = nextindex(js, name, j);
	}
	return nil;
}

nextindex(s, t: string, from: int): int
{
	if(from >= len s)
		return -1;
	k := index(s[from:], t);
	if(k < 0)
		return -1;
	return from + k;
}

isalnum(c: int): int
{
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9';
}

# whether n is in the document (not removed, nor in a shadow tree or
# another fragment)
cached(c: list of (string, ref Css->Sheet), key: string): int
{
	for(; c != nil; c = tl c)
		if((hd c).t0 == key)
			return 1;
	return 0;
}

# the node after n in the document's tree order; 0 after the last
preorder(d: ref Dom->Doc, n: int): int
{
	if(d.nodes[n].first != 0)
		return d.nodes[n].first;
	for(; n != 0 && n != 1; n = d.nodes[n].parent)
		if(d.nodes[n].next != 0)
			return d.nodes[n].next;
	return 0;
}

indoc(d: ref Dom->Doc, n: int): int
{
	for(; n != 0; n = d.nodes[n].parent)
		if(n == 1)
			return 1;
		else if(d.nodes[n].name == "template" && d.nodes[n].ns == Dom->HTML)
			return 0;	# (its contents are a document of their own)
	return 0;
}

# the sheets the page's shadow trees link or import, fetched for style.b
# to find
shadowsheets(p: ref Pg)
{
	if(p.doc.shadows == nil)
		return;
	for(depth := 0; depth < 5; depth++) {
		urls := style->shadowimports(p.doc, p.env);
		if(urls == nil)
			break;
		got := came(p, "style-src-elem", fetchall(p.url, let(p, "style-src-elem", urls), nil));
		for(; urls != nil; urls = tl urls) {
			(data, ctype, err) := fetched(got, hd urls);
			if(err != nil) {
				p.errors = hd urls + ": " + err :: p.errors;
				data = nil;
			}
			style->addimport(hd urls, css->parse(html->cssdecode(data, param(ctype, "charset"), nil, p.doc.charset)));
		}
	}
}

applysheets(p: ref Pg, a: array of (string, string, string, int))
{
	d := p.doc;
	i: int;
	urls: list of string;
	for(i = 0; i < len a; i++)
		if(a[i].t1 != nil && !cached(p.sheetcache, a[i].t1 + " " + a[i].t2))
			urls = a[i].t1 :: urls;
	got: list of ref Got;
	if(urls != nil)
		got = came(p, "style-src-elem", sheetsgot(p, urls));
	# a sheet linked (or written inline) again is parsed once: the
	# parsed form is never changed, and each use keeps its own place
	# in the cascade.  (GitHub links some of its largest sheets five
	# and six times; parsed each time they took 200M.)
	parsed := p.sheetcache;
	for(i = 0; i < len a; i++) {
		(text, u, hint, owner) := a[i];
		key := "\u0000" + text;
		if(u != nil)
			key = u + " " + hint;
		sh: ref Css->Sheet;
		for(l := parsed; l != nil; l = tl l)
			if((hd l).t0 == key && (hd l).t1.quirk == (d.quirks == 1)) {
				sh = (hd l).t1;
				break;
			}
		if(sh != nil) {
			if(u == nil)
				u = d.url;
			p.styles.add(sh, Style->Author, u, owner);
			continue;
		}
		if(u == nil) {
			sh = css->parse(text);
			if(d.quirks == 1)
				css->quirksheet(sh);
			parsed = (key, sh) :: parsed;
			p.styles.add(sh, Style->Author, d.url, owner);
			continue;
		}
		(data, ctype, err) := fetched(got, u);
		if(member(u, p.owed))
			continue;
		if(err != nil) {
			p.errors = u + ": " + err :: p.errors;
			continue;
		}
		if((d.quirks != 1 || elsewhere(got, u, d.url)) && ctype != nil && lower(mediatype(ctype)) != "text/css") {
			# in standards mode a linked sheet must be served as text/css (HTML §4.2.4.3; content-type-000)
			p.errors = u + ": not text/css (" + ctype + ")" :: p.errors;
			continue;
		}
		sh = css->parse(html->cssdecode(data, param(ctype, "charset"), hint, d.charset));
		if(d.quirks == 1)
			css->quirksheet(sh);
		parsed = (key, sh) :: parsed;
		p.styles.add(sh, Style->Author, u, owner);
		if(p.env.scripting && !elsewhere(got, u, d.url) && !prefix(u, "file:"))	# (as it came, for a script that asks: linktext)
			p.linktexts = (key, data, param(ctype, "charset")) :: p.linktexts;
	}
	# kept: what these sheets are (a <style> rewritten many times leaves
	# only its last text)
	keep: list of (string, ref Css->Sheet);
	for(l := parsed; l != nil; l = tl l) {
		(k, nil) := hd l;
		for(j := 0; j < len a; j++)
			if(a[j].t1 == nil && k == "\u0000" + a[j].t0 || a[j].t1 != nil && k == a[j].t1 + " " + a[j].t2) {
				keep = hd l :: keep;
				break;
			}
	}
	p.sheetcache = keep;
	texts: list of (string, array of byte, string);
	for(tl0 := p.linktexts; tl0 != nil; tl0 = tl tl0)
		if((hd tl0).t0[0] == '@' || cached(keep, (hd tl0).t0))
			texts = hd tl0 :: texts;
	p.linktexts = texts;
	shadowsheets(p);
	# @import, to a depth of 4
	for(depth := 0; depth < 4; depth++) {
		urls = p.styles.imports(p.env);
		if(urls == nil)
			break;
		got = came(p, "style-src-elem", sheetsgot(p, let(p, "style-src-elem", urls)));
		for(; urls != nil; urls = tl urls) {
			(data, ctype, err) := fetched(got, hd urls);
			if(member(hd urls, p.owed))
				continue;
			if(err != nil) {
				p.errors = hd urls + ": " + err :: p.errors;
				data = nil;
			} else if((d.quirks != 1 || elsewhere(got, hd urls, d.url)) && ctype != nil && lower(mediatype(ctype)) != "text/css") {
				p.errors = hd urls + ": not text/css (" + ctype + ")" :: p.errors;
				data = nil;
			}
			if(err == nil && p.env.scripting && !elsewhere(got, hd urls, d.url) && !prefix(hd urls, "file:"))
				p.linktexts = ("@" + hd urls, data, param(ctype, "charset")) :: p.linktexts;
			style->addimport(hd urls, css->parse(html->cssdecode(data, param(ctype, "charset"), nil, d.charset)));
		}
		p.styles.idx = nil;
	}
	p.brought = nil;
}

# the text of the sheet link n has brought, if it is the page's own to
# read (CSSOM 6.2: its origin-clean flag); whether it is
Pg.linktext(p: self ref Pg, n: int, url: string): (int, string)
{
	d := p.doc;
	if(n == 0) {	# (an @import's, by its address)
		for(l := p.linktexts; l != nil; l = tl l)
			if((hd l).t0 == "@" + url)
				return (1, html->cssdecode((hd l).t1, (hd l).t2, nil, d.charset));
		return (0, nil);
	}
	if((href := d.attr(n, "href")) == nil)
		return (0, nil);
	hint := d.attr(n, "charset");
	key := d.encquery(style->resolveurl(d.url, href)) + " " + hint;
	for(l := p.linktexts; l != nil; l = tl l)
		if((hd l).t0 == key)
			return (1, html->cssdecode((hd l).t1, (hd l).t2, hint, d.charset));
	return (0, nil);
}

# Sheets for p.  A script that asks for a style has them fetched in its
# own name space, which gives nothing of another origin's that is not
# sent for any (originfs): those are owed, had by the browser (bring)
# and the page styled again.  A sheet of a CDN's that a script linked was
# never there, if a script's was the first question asked after it.
# Once its scripts run all it lacks are: fetched here, the page was held,
# and its scripts and timers with it, for as long as the server took.
sheetsgot(p: ref Pg, urls: list of string): list of ref Got
{
	got: list of ref Got;
	todo: list of string;
	for(; urls != nil; urls = tl urls) {
		for(l := p.brought; l != nil; l = tl l)
			if((hd l).url == hd urls)
				break;
		if(l != nil)
			got = hd l :: got;
		else if(!member(hd urls, p.owed))
			todo = hd urls :: todo;
	}
	if(todo == nil)
		return got;
	if(p.later) {
		l: list of string;
		for(; todo != nil; todo = tl todo)
			if(prefix(hd todo, "data:") || prefix(hd todo, "file:") || prefix(hd todo, "blob:") || member(hd todo, p.had))
				l = hd todo :: l;	# (here already, or a script has had it)
			else
				p.owed = hd todo :: p.owed;
		if((todo = l) == nil)
			return got;
	}
	for(f := fetchall(p.url, todo, nil); f != nil; f = tl f) {
		g := hd f;
		if(g.err != nil && index(g.err, "blocked by CORS") >= 0)
			p.owed = g.url :: p.owed;
		got = g :: got;
	}
	return got;
}

Pg.bring(p: self ref Pg): int
{
	l, wait: list of string;
	for(o := p.owed; o != nil; o = tl o)
		if(member(hd o, p.coming))
			wait = hd o :: wait;
		else
			l = hd o :: l;
	if(l == nil)
		return 0;
	got := fetchall(p.url, l, nil);
	plockp(p);
	for(; got != nil; got = tl got)
		p.brought = hd got :: p.brought;
	p.owed = wait;
	p.sheetkey = nil;
	p.sheetlist = nil;
	p.doc.sheets++;
	p.doc.gen++;
	pdone(p);
	return 1;
}

# The sheet g is of, which one of the page's scripts was fetching (or had
# fetched as it was put in), is as if the page had sent for it: once, and
# not again for itself.  One with neither data nor err is sent for.
Pg.here(p: self ref Pg, g: ref Got)
{
	rest: list of string;
	for(l := p.coming; l != nil; l = tl l)
		if(hd l != g.url)
			rest = hd l :: rest;
	p.coming = rest;
	if(g.data == nil && g.err == nil)
		return;
	p.brought = g :: p.brought;
	rest = nil;
	waited := 0;
	for(l = p.owed; l != nil; l = tl l)
		if(hd l == g.url)
			waited = 1;
		else
			rest = hd l :: rest;
	if(!waited)
		return;
	p.owed = rest;
	p.sheetkey = nil;
	p.sheetlist = nil;
	p.doc.sheets++;
	p.doc.gen++;
}

# ex and ch, measured in the fonts layout sets text in
fontsm: Fonts;
Typeface: import fontsm;

fontmetrics(family: list of string, weight, italic: int, size: real): (real, real)
{
	if(fontsm == nil)
		fontsm = layout->fontmod();
	f := fontsm->face(family, weight, italic, size);
	if(f == nil)
		return (size/2.0, size/2.0);
	# ch where no font named has a "0": half an em, an em upright (Values 4 §6.1.1;
	# ch-unit-019's icon font).  A downloaded family without one in its
	# ranges passes it to the next named (ch-unit-018)
	nweb := 0;
	for(t := f; t != nil && t.parts != nil; t = t.next) {
		nweb++;
		one := ref *t;
		one.next = nil;
		if(one.has('0'))
			return (f.xheight(), f.width("0"));
	}
	if(nweb > 0 && nweb >= len family)
		return (f.xheight(), -1.0);	# (none: the ch unit takes its fallback)
	return (f.xheight(), f.width("0"));
}

# the ch unit upright, and ic in vertical lines: the vertical advance
# of c ("0", 水) in the first font named that has it, -1.0 where none has
fontvch(family: list of string, weight, italic: int, size: real, c: int): real
{
	if(fontsm == nil)
		fontsm = layout->fontmod();
	f := fontsm->face(family, weight, italic, size);
	if(f == nil || !f.has(c))
		return -1.0;
	return fontsm->vadvance(f, c);
}

# the ic unit: the advance of 水 in the first font named that has it,
# an em where none has (Values 4 §6.1.1)
fontic(family: list of string, weight, italic: int, size: real): real
{
	if(fontsm == nil)
		fontsm = layout->fontmod();
	f := fontsm->face(family, weight, italic, size);
	if(f == nil || !f.has(16r6C34))
		return size;
	return f.width("\u6c34");
}

fontnormal(family: list of string, weight, italic: int, size: real): real
{
	if(fontsm == nil)
		fontsm = layout->fontmod();
	f := fontsm->face(family, weight, italic, size);
	if(f == nil)
		return 0.0;
	return f.normal;
}

# ---- @font-face ----

Fontsrc: adt {
	family:	string;
	weight, italic:	int;
	ranges:	array of int;
	url:	string;
	desc:	ref Fonts->Desc;
	key:	string;	# its rule, as text, and what its URLs are relative to
};

# The faces fetched for a page are its own, and closed when it is (the
# module kept every face it was given: 23 MB more for each visit to
# bbc.com).  Each page has a set of them in the fonts module, the one in
# use while that page is styled, laid out or painted (plockp): a frame's
# document does not see its page's faces, nor its page the frame's.

# plk, with p's fonts
plockp(p: ref Pg)
{
	plock();
	layout->snapping(!p.wheeling);	# (whoever held it last may have been killed as it scrolled)
	{
		layout->fontmod()->useset(p.fonts);
	} exception e {
	"*" =>
		punlock();	# (no memory for its list of sets)
		raise e;
	}
}

# For whoever asks Layout more than one of the questions below at once:
# the lock, with Layout reading p's document; and done with it, whatever
# was raised between.
Pg.take(p: self ref Pg)
{
	plockp(p);
	{
		layout->boxes(p.root, 0);	# (its document the one read)
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
}

Pg.give(p: self ref Pg)
{
	pdone(p);
}

Pg.close(p: self ref Pg)
{
	p.closed = 1;
	plock();
	pdone(p);
}

# Done with plk for something done to page p.  A script's layout, a
# picture that came, a paint, may have been waiting for plk when the page
# was closed, or come after: what it had the modules keep of the page
# (its boxes, their pictures, its styles) is let go again, or it was kept
# until four other pages had come and gone (150 MB of a Pi's images,
# page-fuzz 4320065).
pdone(p: ref Pg)
{
	if(p.closed) {
		{
			forget(p);
		} exception {
		"*" =>
			;	# (no memory: a list made again without it)
		}
	}
	punlock();
}

# what the modules keep of a page
forget(p: ref Pg)
{
	style->unmoved(p.doc);
	if(p.fonts != 0)
		layout->fontmod()->dropset(p.fonts);
	p.fonts = 0;
	# and what layout kept of it, and its background images
	layout->forgetdoc(p.doc);
	sized = nil;	# (each holds its picture)
	layout->discard(p.root, nil);
	if(p.drawn != nil)
		layout->discard(p.drawn.root, nil);
	p.drawn = nil;
	style->forgetdoc(p.doc);
	if(curdoc == p.doc)
		curdoc = nil;
	if(curpg == p)
		curpg = nil;
	if(svgdoc == p.doc)
		svgdoc = nil;
	if(animdoc == p.doc)
		animdoc = nil;	# (either kept the last page with scripts whole)
	if(svgseen.t0 == p.doc)
		svgseen = (nil, 0, 0);
	if(iddoc == p.doc) {
		iddoc = nil;
		idtab = nil;
	}
	if(bgpage == p) {
		layout->clearbgimages();
		bgpage = nil;
	}
}

# Download the faces @font-face rules describe that this document's
# text needs (by unicode-range), in formats we read, and register them
# with the fonts layout uses; done again when its sheets change, only
# what is new fetched, and what no rule describes now is gone
# (web-font-no-longer-accessible-when-stylesheet-removed).
# locked: plk is held.
# Everything done holding plk has a handler that lets go of it, however
# little it does: a list's cell refused, the heap full, leaves it held
# by a process that goes on, and no page is laid out or painted again,
# whichever session's (page-fuzz 4310046 ended with every session
# waiting for it and nobody at work holding it).
loadfonts(p: ref Pg, locked: int)
{
	fm := layout->fontmod();
	srcs: list of ref Fontsrc;
	if(!locked)
		plock();
	{
		if(setting("fonts") != "system") {	# (the faces the system has, nothing fetched)
			(layered, fl) := p.styles.faces(p.env);
			o: list of ref Fontsrc;
			for(; fl != nil; fl = tl fl)
				if((f := fontface((hd fl).t0, (hd fl).t1)) != nil)
					o = f :: o;
			for(; o != nil; o = tl o)
				srcs = hd o :: srcs;
			for(l := p.styles.sheets; l != nil && !layered; l = tl l) {
				(sh, nil, base, nil) := hd l;
				srcs = fontrules(p, sh.rules, base, srcs);
			}
		}
		if(p.fonts == 0)
			p.fonts = fm->newset();
		fm->useset(p.fonts);
		featurevalues(p, fm);
		fm->nopalettes();
		for(ps := p.styles.sheets; ps != nil; ps = tl ps) {
			(psh, nil, pbase, nil) := hd ps;
			palettevalues(p, psh.rules, pbase, fm);
		}
	} exception e {
	"*" =>
		if(!locked)
			pdone(p);
		raise e;
	}
	if(!locked)
		pdone(p);
	# (the last rule first here, as srcs is)
	same := 1;
	kl := p.fontkeys;
	for(s := srcs; s != nil && same; s = tl s)
		if(kl == nil || hd kl != (hd s).key)
			same = 0;
		else
			kl = tl kl;
	if(same && kl == nil)
		return;
	had := p.fontkeys;
	p.fontkeys = nil;
	used := doctext(p.doc);
	urls, keys: list of string;	# the first rule first, as they are registered
	keep: list of ref Fontsrc;
	for(s = srcs; s != nil; s = tl s) {
		f := hd s;
		keys = f.key :: keys;
		if(!member(f.key, had) && needed(f.ranges, used)) {
			urls = f.url :: urls;
			keep = f :: keep;
		}
	}
	for(kl = keys; kl != nil; kl = tl kl)
		p.fontkeys = hd kl :: p.fontkeys;
	got: list of ref Got;
	# (with the page's lock held and its scripts waiting, one that does
	# not come in the three seconds text waits for a font (Fonts 4
	# 4.9) is gone without: a server that answers when the page asks
	# it to had the page wait for itself, for good)
	if(urls != nil)
		got = came(p, "font-src", fetchwithin(p.url, let(p, "font-src", urls), nil, 3000 * locked));
	phase(sys->sprint("fonts: fetched (%d)", len got));
	if(!locked)
		plock();
	{
		addfonts(p, fm, keep, got);
		if(had != nil)
			fm->orderfaces(keys);
	} exception e {
	"*" =>
		if(!locked)
			pdone(p);
		raise e;
	}
	if(!locked)
		pdone(p);
}

# the faces fetched, put in the page's set; plk is held
addfonts(p: ref Pg, fm: Fonts, keep: list of ref Fontsrc, got: list of ref Got)
{
	if(p.fonts == 0)
		return;	# closed while they were on their way
	fm->useset(p.fonts);
	for(; keep != nil; keep = tl keep) {
		f := hd keep;
		(data, nil, err) := fetched(got, f.url);
		tf := sys->millisec();
		if(err == nil)
			err = fm->addfacedesc(f.family, f.desc, f.ranges, data, f.key);
		if(ptime)
			sys->fprint(sys->fildes(2), "page: font %s: %d bytes, read %d ms\n", f.url, len data, sys->millisec() - tf);
		if(err != nil)
			p.errors = f.url + ": " + err :: p.errors;
	}
}

# font-feature-settings' value (Fonts 4 §6.12): normal, or a list of
# a tag and on, off or a whole number; nil for normal or an error
featuresettings(x: array of ref Css->Tok): list of (string, int)
{
	r: list of (string, int);
	for(i := 0; i < len x; ) {
		if(x[i].kind != Css->Kstring || len x[i].s != 4)
			return nil;
		tag := x[i++].s;
		val := 1;
		if(i < len x && x[i].kind == Css->Knumber) {
			if(!(x[i].flag & 1) || x[i].n < 0.0)
				return nil;
			val = int x[i++].n;
		} else if(i < len x && x[i].kind == Css->Kident) {
			case lower(x[i++].s) {
			"on" =>	val = 1;
			"off" =>	val = 0;
			* =>	return nil;
			}
		}
		r = (tag, val) :: r;
		if(i < len x) {
			if(x[i].kind != Css->Kcomma)
				return nil;
			i++;
		}
	}
	o: list of (string, int);
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

# ---- @font-palette-values (Fonts 4 §9.2) ----

# the document's, in its order: the last of a name and family counts
palettevalues(p: ref Pg, rs: array of ref Css->Rule, base: string, fm: Fonts)
{
	for(i := 0; i < len rs; i++)
		pick r := rs[i] {
		Media =>
			if(style->mediamatch(r.cond, p.env))
				palettevalues(p, r.rules, base, fm);
		Supports =>
			if(style->supports(r.cond))
				palettevalues(p, r.rules, base, fm);
		Scope =>
			palettevalues(p, r.rules, base, fm);
		Starting =>
			palettevalues(p, r.rules, base, fm);
		Layer =>
			palettevalues(p, r.rules, base, fm);
		Import =>
			(sh, u) := style->importof(r, base, p.env);
			if(sh != nil && importing < 8) {
				importing++;
				palettevalues(p, sh.rules, u, fm);
				importing--;
			}
		Other =>
			if(r.name != "font-palette-values")
				continue;
			nm := "";
			for(k := 0; k < len r.prelude; k++)
				case r.prelude[k].kind {
				Css->Kws =>
					;
				Css->Kident =>
					if(nm != "")
						nm = "?";
					else
						nm = r.prelude[k].s;
				* =>
					nm = "?";
				}
			if(len nm < 3 || nm[0:2] != "--")
				continue;
			base := 0;
			fams: list of string;
			over: list of (int, int);
			ds := css->parsedecls(css->tostring(r.block));
			for(k = 0; k < len ds; k++) {
				v := ds[k].val;
				case ds[k].name {
				"font-family" =>
					fams = ffvfamilies(v);
				"base-palette" =>
					if(len v != 1)
						break;
					if(v[0].kind == Css->Knumber && v[0].flag & 1 && v[0].n >= 0.0 && v[0].n < 65536.0)
						base = int v[0].n;
					else if(v[0].kind == Css->Kident && lower(v[0].s) == "light")
						base = Fonts->Plight;
					else if(v[0].kind == Css->Kident && lower(v[0].s) == "dark")
						base = Fonts->Pdark;
				"override-colors" =>
					(ok, o) := overcolors(v);
					if(ok)
						over = o;
				}
			}
			for(; fams != nil; fams = tl fams)
				fm->addpalette(nm, hd fams, base, over);
		}
}

# override-colors: an entry's number and a colour, between commas; one
# that is not leaves the whole declaration out
overcolors(v: array of ref Css->Tok): (int, list of (int, int))
{
	r: list of (int, int);
	st := 0;
	for(i := 0; i <= len v; i++) {
		if(i < len v && v[i].kind != Css->Kcomma)
			continue;
		x := v[st:i];
		st = i + 1;
		while(len x > 0 && x[0].kind == Css->Kws)
			x = x[1:];
		if(len x < 2)
			return (0, nil);
		(iok, e) := style->wholenum(x[0:1]);
		if(!iok || e < 0)
			return (0, nil);
		(ok, c) := style->color(x[1:]);
		if(!ok || c == Style->Ccurrent)
			return (0, nil);
		r = (e, c) :: r;
	}
	o: list of (int, int);
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return (1, o);
}

# ---- @font-feature-values (Fonts 4 §6.9) ----

# The values a rule gives a name, for a family, with the layer the
# rule is in ("" unlayered) and its place in the document
Ffv: adt {
	family, kind, name:	string;
	vals:	array of int;
	layer:	string;
	seq:	int;
};

# Register the document's @font-feature-values with the fonts: those
# of later layers over earlier, unlayered rules over all, and in one
# layer the last in the document (as the cascade orders declarations)
featurevalues(p: ref Pg, fm: Fonts)
{
	layers: list of string;	# the layer order as met, reversed
	acc: list of ref Ffv;
	seq := 0;
	for(l := p.styles.sheets; l != nil; l = tl l) {
		(sh, nil, nil, nil) := hd l;
		(acc, layers, seq) = ffvrules(p, sh.rules, "", acc, layers, seq);
	}
	if(acc == nil)
		return;
	nl := 0;
	for(ll := layers; ll != nil; ll = tl ll)
		nl++;
	a := array[seq] of (int, ref Ffv);
	n := 0;
	for(; acc != nil; acc = tl acc) {
		e := hd acc;
		rank := nl;	# unlayered
		if(e.layer != "") {
			k := nl;
			for(ll = layers; ll != nil; ll = tl ll) {
				k--;
				if(hd ll == e.layer)
					break;
			}
			rank = k;
		}
		a[n++] = (rank, e);
	}
	for(i := 1; i < n; i++)
		for(j := i; j > 0 && (a[j].t0 < a[j-1].t0 || a[j].t0 == a[j-1].t0 && a[j].t1.seq < a[j-1].t1.seq); j--)
			(a[j], a[j-1]) = (a[j-1], a[j]);
	for(i = 0; i < n; i++) {
		e := a[i].t1;
		fm->addfeaturevalues(e.family, e.kind, e.name, e.vals);
	}
}

ffvrules(p: ref Pg, rs: array of ref Css->Rule, layer: string,
	acc: list of ref Ffv, layers: list of string, seq: int): (list of ref Ffv, list of string, int)
{
	for(i := 0; i < len rs; i++)
		pick r := rs[i] {
		Media =>
			if(style->mediamatch(r.cond, p.env))
				(acc, layers, seq) = ffvrules(p, r.rules, layer, acc, layers, seq);
		Supports =>
			if(style->supports(r.cond))
				(acc, layers, seq) = ffvrules(p, r.rules, layer, acc, layers, seq);
		Scope =>
			(acc, layers, seq) = ffvrules(p, r.rules, layer, acc, layers, seq);
		Starting =>
			(acc, layers, seq) = ffvrules(p, r.rules, layer, acc, layers, seq);
		Layer =>
			for(nl := r.names; nl != nil; nl = tl nl) {
				full := hd nl;
				if(layer != "")
					full = layer + "." + full;
				ll: list of string;
				for(ll = layers; ll != nil; ll = tl ll)
					if(hd ll == full)
						break;
				if(ll == nil)
					layers = full :: layers;
				if(r.rules != nil)
					(acc, layers, seq) = ffvrules(p, r.rules, full, acc, layers, seq);
			}
		Other =>
			if(r.name != "font-feature-values")
				continue;
			blk := ffvblock(r.block);
			for(fams := ffvfamilies(r.prelude); fams != nil; fams = tl fams)
				for(vl := blk; vl != nil; vl = tl vl) {
					(kind, name, vals) := hd vl;
					acc = ref Ffv(hd fams, kind, name, vals, layer, seq++) :: acc;
				}
		}
	return (acc, layers, seq);
}

# the prelude's family names: idents (several make one name) or
# strings, between commas
ffvfamilies(v: array of ref Css->Tok): list of string
{
	r: list of string;
	cur := "";
	for(i := 0; i <= len v; i++) {
		if(i == len v || v[i].kind == Css->Kcomma) {
			if(cur != "")
				r = cur :: r;
			cur = "";
			continue;
		}
		case v[i].kind {
		Css->Kstring =>
			cur = v[i].s;
			if(cur == "")
				cur = "\u0001";	# the empty name (style.b's families())
		Css->Kident =>
			if(cur != "")
				cur += " ";
			cur += v[i].s;
		}
	}
	return r;
}

# the block's @stylistic, @styleset ... blocks, as (kind, name, values):
# each declaration a name and its whole numbers; a value that is not
# one leaves the declaration out
ffvblock(v: array of ref Css->Tok): list of (string, string, array of int)
{
	r: list of (string, string, array of int);
	for(i := 0; i < len v; i++) {
		if(v[i].kind != Css->Katkeyword)
			continue;
		kind := v[i].s;
		case kind {
		"stylistic" or "styleset" or "character-variant" or "swash" or "ornaments" or "annotation" =>
			;
		* =>
			continue;
		}
		j := i + 1;
		while(j < len v && v[j].kind == Css->Kws)
			j++;
		if(j >= len v || v[j].kind != Css->Kblock || v[j].s != "{")
			continue;
		b := v[j].kids;
		i = j;
		for(k := 0; k < len b; ) {
			while(k < len b && (b[k].kind == Css->Kws || b[k].kind == Css->Ksemicolon))
				k++;
			if(k >= len b)
				break;
			e := k;
			while(e < len b && b[e].kind != Css->Ksemicolon)
				e++;
			d := b[k:e];
			k = e;
			# name : n n ...
			if(len d < 3 || d[0].kind != Css->Kident)
				continue;
			c := 1;
			while(c < len d && d[c].kind == Css->Kws)
				c++;
			if(c >= len d || d[c].kind != Css->Kcolon)
				continue;
			nums: list of int;
			nn := 0;
			ok := 1;
			for(c++; c < len d; c++) {
				if(d[c].kind == Css->Kws)
					continue;
				if(d[c].kind != Css->Knumber || !(d[c].flag & 1) || d[c].n < 0.0) {
					ok = 0;
					break;
				}
				nums = int d[c].n :: nums;
				nn++;
			}
			if(!ok || nn == 0)
				continue;
			# one value but for styleset (any) and character-variant (two)
			if(nn > 1 && kind != "styleset" && (kind != "character-variant" || nn > 2))
				continue;
			vals := array[nn] of int;
			for(; nums != nil; nums = tl nums)
				vals[--nn] = hd nums;
			r = (kind, d[0].s, vals) :: r;
		}
	}
	o: list of (string, string, array of int);
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

fontrules(p: ref Pg, rs: array of ref Css->Rule, base: string, acc: list of ref Fontsrc): list of ref Fontsrc
{
	for(i := 0; i < len rs; i++)
		pick r := rs[i] {
		Fontface =>
			if((f := fontface(r.decls, base)) != nil)
				acc = f :: acc;
		Media =>
			if(style->mediamatch(r.cond, p.env))
				acc = fontrules(p, r.rules, base, acc);
		Supports =>
			if(style->supports(r.cond))
				acc = fontrules(p, r.rules, base, acc);
		Scope =>	# (what names something is the document's, not the scope's)
			acc = fontrules(p, r.rules, base, acc);
		Starting =>
			acc = fontrules(p, r.rules, base, acc);
		Container =>	# (whatever it asks)
			acc = fontrules(p, r.rules, base, acc);
		Layer =>
			acc = fontrules(p, r.rules, base, acc);
		Import =>
			(sh, u) := style->importof(r, base, p.env);
			if(sh != nil && importing < 8) {
				importing++;
				acc = fontrules(p, sh.rules, u, acc);
				importing--;
			}
		}
	return acc;
}

importing := 0;	# how deep in sheets that @import others

fontface(decls: array of ref Css->Decl, base: string): ref Fontsrc
{
	f := ref Fontsrc(nil, 400, 0, nil, nil, ref Fonts->Desc(0, 0, 0.0, 0.0, -1, 0.0, 0.0, nil, nil, nil), base);	# auto: the font's own ranges (Fonts 4 §4)
	for(i := 0; i < len decls; i++) {
		d := decls[i];
		v := d.val;
		f.key += "\n" + d.name + ":" + css->tostring(v);
		case d.name {
		"font-family" =>
			f.family = "";
			for(j := 0; j < len v; j++)
				case v[j].kind {
				Css->Kstring =>
					f.family = v[j].s;
					if(f.family == "")
						f.family = "\u0001";	# the empty name (style.b's families())
				Css->Kident =>
					if(f.family != "")
						f.family += " ";
					f.family += v[j].s;
				}
			f.family = lower(f.family);
		"font-weight" =>
			# auto (the font's range), or one or two weights
			(a, b, auto) := descrange(v, 400.0);
			if(b < a)
				(a, b) = (b, a);	# a range is never decreasing (Fonts 4 §4.4: swapped)
			if(auto)
				(f.desc.wmin, f.desc.wmax) = (0, 0);
			else
				(f.desc.wmin, f.desc.wmax) = (int a, int b);
			f.weight = 400;
			if(!auto)
				f.weight = int a;
		"font-stretch" or "font-width" =>
			(a, b, auto) := descrange(v, 100.0);
			if(b < a)
				(a, b) = (b, a);
			if(auto)
				(f.desc.smin, f.desc.smax) = (0.0, 0.0);
			else
				(f.desc.smin, f.desc.smax) = (a, b);
		"font-style" =>
			# auto, normal, italic, or oblique [angle [angle]]
			x := nows(v);
			if(len x > 0 && x[0].kind == Css->Kident)
				case lower(x[0].s) {
				"auto" =>
					f.desc.style = -1;
				"normal" =>
					f.desc.style = 0;
				"italic" =>
					f.desc.style = 1;
					f.italic = 1;
				"oblique" =>
					f.desc.style = 2;
					f.italic = 1;
					(f.desc.amin, f.desc.amax) = (14.0, 14.0);
					if(len x >= 2) {
						f.desc.amin = degrees(x[1]);
						f.desc.amax = f.desc.amin;
					}
					if(len x >= 3)
						f.desc.amax = degrees(x[2]);
					if(f.desc.amax < f.desc.amin)
						(f.desc.amin, f.desc.amax) = (f.desc.amax, f.desc.amin);
				}
		"font-variation-settings" =>
			x := nows(v);
			r: list of (string, real);
			for(j := 0; j + 1 < len x; j += 3)
				if(x[j].kind == Css->Kstring && x[j+1].kind == Css->Knumber)
					r = (x[j].s, x[j+1].n) :: r;
			for(; r != nil; r = tl r)
				f.desc.vars = hd r :: f.desc.vars;
		"font-feature-settings" =>
			f.desc.feats = featuresettings(nows(v));
		"unicode-range" =>
			f.ranges = uranges(css->tostring(v));
		"ascent-override" or "descent-override" or "line-gap-override" or "size-adjust" =>
			# a percentage of the size, or normal (the font's own)
			x := nows(v);
			if(len x != 1 || !(x[0].kind == Css->Kpercent && x[0].n >= 0.0 || x[0].kind == Css->Kident && lower(x[0].s) == "normal" && d.name != "size-adjust"))
				continue;
			if(f.desc.ov == nil)
				f.desc.ov = array[4] of {* => -1.0};
			k := 0;
			case d.name {
			"descent-override" =>	k = 1;
			"line-gap-override" =>	k = 2;
			"size-adjust" =>	k = 3;
			}
			f.desc.ov[k] = -1.0;
			if(x[0].kind == Css->Kpercent)
				f.desc.ov[k] = x[0].n / 100.0;
		"src" =>
			f.url = fontsrc(v, base);
		}
	}
	if(f.family == nil || f.family == "" || f.url == nil)
		return nil;
	return f;
}

# a descriptor's range: auto, one value or two (Fonts 4 §4.5), named
# weights and widths as numbers
descrange(v: array of ref Css->Tok, dflt: real): (real, real, int)
{
	x := nows(v);
	n: list of real;
	for(i := 0; i < len x; i++) {
		t := x[i];
		val := -1.0;
		if(t.kind == Css->Knumber || t.kind == Css->Kpercent)
			val = t.n;
		else if(t.kind == Css->Kident)
			case lower(t.s) {
			"auto" =>
				return (0.0, 0.0, 1);
			"normal" =>	val = dflt;
			"bold" =>	val = 700.0;
			"ultra-condensed" =>	val = 50.0;
			"extra-condensed" =>	val = 62.5;
			"condensed" =>	val = 75.0;
			"semi-condensed" =>	val = 87.5;
			"semi-expanded" =>	val = 112.5;
			"expanded" =>	val = 125.0;
			"extra-expanded" =>	val = 150.0;
			"ultra-expanded" =>	val = 200.0;
			}
		if(val >= 0.0)
			n = val :: n;
	}
	case len n {
	0 =>
		return (dflt, dflt, 0);
	1 =>
		return (hd n, hd n, 0);
	}
	(b, a) := (hd n, hd tl n);
	if(a > b)
		(a, b) = (b, a);
	return (a, b, 0);
}

degrees(t: ref Css->Tok): real
{
	if(t.kind != Css->Kdimension)
		return 14.0;
	case lower(t.s) {
	"deg" =>	return t.n;
	"rad" =>	return t.n * 180.0 / 3.14159265358979;
	"grad" =>	return t.n * 0.9;
	"turn" =>	return t.n * 360.0;
	}
	return 14.0;
}

nows(v: array of ref Css->Tok): array of ref Css->Tok
{
	n := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind != Css->Kws)
			n++;
	r := array[n] of ref Css->Tok;
	n = 0;
	for(i = 0; i < len v; i++)
		if(v[i].kind != Css->Kws)
			r[n++] = v[i];
	return r;
}

# The first url() in src whose format we read; local() faces are not
# looked for.
fontsrc(v: array of ref Css->Tok, base: string): string
{
	u: string;
	ok := 1;
	for(j := 0; j <= len v; j++) {
		if(j == len v || v[j].kind == Css->Kcomma) {
			if(u != nil && ok)
				return style->resolveurl(base, u);
			u = nil;
			ok = 1;
			continue;
		}
		t := v[j];
		case t.kind {
		Css->Kurl =>
			u = t.s;
		Css->Kfunction =>
			case t.s {
			"url" =>
				for(k := 0; k < len t.kids; k++)
					if(t.kids[k].kind == Css->Kstring)
						u = t.kids[k].s;
				if(u != nil)	# (cross-origin(), integrity(): kept to as it is fetched)
					u += css->reqmods(t.kids);
			"format" =>
				fmt := "";
				for(k := 0; k < len t.kids; k++)
					if(t.kids[k].kind == Css->Kstring || t.kids[k].kind == Css->Kident)
						fmt = lower(t.kids[k].s);
				case fmt {
				"truetype" or "opentype" or "woff" or "woff2" or
				"truetype-variations" or "opentype-variations" or "woff-variations" or "woff2-variations" =>
					;
				* =>
					ok = 0;	# embedded-opentype, svg, collection
				}
			"tech" =>
				for(k := 0; k < len t.kids; k++)
					if(t.kids[k].kind == Css->Kident && !style->fonttech(lower(t.kids[k].s)))
						ok = 0;
			}
		}
	}
	return nil;
}

# "u+0460-052f, u+20b4, u+4??" as pairs; nil (everything) if unreadable
uranges(s: string): array of int
{
	(nil, l) := sys->tokenize(lower(s), ", \t\n");
	r: list of int;
	for(; l != nil; l = tl l) {
		t := hd l;
		if(len t < 3 || t[0:2] != "u+")
			return nil;
		t = t[2:];
		lo := 0;
		hi := 0;
		dash := 0;
		for(i := 0; i < len t; i++) {
			c := t[i];
			d := -1;
			if(c >= '0' && c <= '9')
				d = c - '0';
			else if(c >= 'a' && c <= 'f')
				d = c - 'a' + 10;
			if(c == '-' && !dash) {
				dash = 1;
				hi = 0;
				continue;
			}
			if(c == '?') {
				lo = lo*16;
				hi = hi*16 + 15;
				continue;
			}
			if(d < 0)
				return nil;
			if(dash)
				hi = hi*16 + d;
			else {
				lo = lo*16 + d;
				hi = hi*16 + d;
			}
		}
		r = hi :: lo :: r;
	}
	a := array[len r] of int;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd r;
		r = tl r;
	}
	return a;
}

# the code points the document's text uses, as a bitmap of the BMP
doctext(d: ref Dom->Doc): array of byte
{
	b := array[65536/8] of {* => byte 0};
	for(n := 1; n < d.n; n++) {
		nd := d.nodes[n];
		if(nd.kind != Dom->Text)
			continue;
		s := nd.text;
		for(i := 0; i < len s; i++)
			if(s[i] < 65536)
				b[s[i]>>3] |= byte (1 << (s[i]&7));
	}
	# what generated content and form controls may show
	for(c := 16r20; c < 16r7F; c++)
		b[c>>3] |= byte (1 << (c&7));
	return b;
}

needed(ranges: array of int, used: array of byte): int
{
	if(ranges == nil)
		return 1;
	for(i := 0; i + 1 < len ranges; i += 2)
		for(c := ranges[i]; c <= ranges[i+1] && c < 65536; c++)
			if(int used[c>>3] & (1 << (c&7)))
				return 1;
	return 0;
}

# <object data=...>: fetch each, and keep those whose data is an image
# (or a document, shown as an empty frame until there are nested
# documents).  The rest fall back to their contents: data that fails to
# load, or is of a type we cannot show (HTML 4.01 §13.3.1; Acid2).
findobjects(p: ref Pg)
{
	d := p.doc;
	urls: list of (int, string);
	for(n := 1; n < d.n; n++) {
		nd := d.nodes[n];
		if(nd.kind != Dom->Element || nd.tag != Dom->Tobject && nd.tag != Dom->Tembed || nd.ns != Dom->HTML)
			continue;
		an := "data";
		if(nd.tag == Dom->Tembed)
			an = "src";	# <embed src> shows an image as <object data> does (aspect-ratio/replaced-element-018)
		if((data := d.attr(n, an)) == nil) {
			if(d.policies != nil && d.attr(n, "type") != nil)
				csp->url(d, "object-src", n, "", 0);	# (a plugin of none: it is told of)
			continue;
		}
		u := d.encquery(style->resolveurl(d.url, data));
		if(d.policies != nil && !csp->url(d, "object-src", n, u, 0))
			continue;
		urls = (n, u) :: urls;
	}
	if(urls == nil)
		return;
	ul: list of string;
	for(l := urls; l != nil; l = tl l)
		ul = (hd l).t1 :: ul;
	got := came(p, "object-src", fetchall(p.url, ul, nil));
	r: list of (int, int, string);
	for(l = urls; l != nil; l = tl l) {
		(n, u) := hd l;
		(data, ctype, err) := fetched(got, u);
		if(err != nil)
			continue;
		ct := lower(ctype);
		if(decodeimage(data, ctype, u) != nil)
			if(issvg(data, ctype, u) && reaches(data))
				r = (n, Layout->Osvg, u) :: r;	# a document of its own, though as large as it is as a picture
			else
				r = (n, Layout->Oimage, u) :: r;
		else if(prefix(ct, "text/html") || prefix(ct, "application/xhtml") || prefix(ct, "text/plain"))
			r = (n, Layout->Odoc, u) :: r;
	}
	# (one before those it holds: urls has the last first)
	p.objects = nil;
	for(; r != nil; r = tl r) {
		(n, nil, nil) := hd r;
		if(inother(p, n) != 1)
			p.objects = hd r :: p.objects;
	}
}

# whether n is of a box, as far as display says
shownat(p: ref Pg, n: int): int
{
	c := p.computed;
	for(; c != nil && n > 1 && n < len c.st; n = p.doc.nodes[n].parent)
		if(c.st[n] != nil && c.st[n].display == Style->Dnone)
			return 0;
	return 1;
}

# whether an object or embed is in an <object> or a media element that
# shows something of its own, and so shows nothing (HTML 4.8.6, 4.8.7);
# 2, in an <object> not yet known for what it is
inother(p: ref Pg, n: int): int
{
	d := p.doc;
	for(a := d.nodes[n].parent; a > 1; a = d.nodes[a].parent) {
		if(d.nodes[a].ns != Dom->HTML)
			continue;
		case d.nodes[a].tag {
		Dom->Tvideo or Dom->Taudio =>
			return 1;
		Dom->Tobject =>
			if(isobject(p, a) != 0)
				return 1;
			if(p.live && (u := objecturl(d, a)) != nil && ((pic := picof(p, u)) == nil || objkind(pic) != 0))
				return 2;
		}
	}
	return 0;
}

# what the object or embed n asks for: its data's address, or nil
objecturl(d: ref Dom->Doc, n: int): string
{
	nd := d.nodes[n];
	if(nd.kind != Dom->Element || nd.tag != Dom->Tobject && nd.tag != Dom->Tembed || nd.ns != Dom->HTML)
		return nil;
	an := "data";
	if(nd.tag == Dom->Tembed)
		an = "src";
	if((u := d.attr(n, an)) == nil)
		return nil;
	if((b := d.attr(n, "\u0000blob")) != nil)
		return b;	# (dom.js's blobimage)
	return d.encquery(style->resolveurl(d.url, u));
}

# the objects a script has put in, or given other data, since
# findobjects looked: not yet known for what they are.  One no longer
# what was found is forgotten.
newobjects(p: ref Pg): list of (int, string)
{
	(d, c) := (p.doc, p.computed);
	objs: list of (int, int, string);
	gone := 0;
	for(l := p.objects; l != nil; l = tl l) {
		(n, kind, u) := hd l;
		if(kind == Layout->Osized || objecturl(d, n) == u)
			objs = hd l :: objs;
		else {
			gone = 1;
			d.gen++;
			dom->restyle(d, n);
		}
	}
	if(gone)
		p.objects = objs;
	r: list of (int, string);
	for(n := 2; c != nil && n < d.n && n < len c.st; n++) {
		if((tag := d.nodes[n].tag) != Dom->Tobject && tag != Dom->Tembed || c.st[n] == nil || c.st[n].display == Style->Dnone)
			continue;	# (one not shown loads nothing, HTML 4.8.7)
		if((u := objecturl(d, n)) == nil || isobject(p, n) != 0 || inother(p, n))
			continue;
		if(p.live && lower(unfrag(u)) == "about:blank") {	# (a document, had at once)
			p.objects = (n, Layout->Odoc, u) :: p.objects;
			d.gen++;
			dom->restyle(d, n);
			continue;
		}
		r = (n, u) :: r;
	}
	return r;
}

# what p.objects has n as, 0 for nothing
isobject(p: ref Pg, n: int): int
{
	for(l := p.objects; l != nil; l = tl l)
		if((hd l).t0 == n && (hd l).t1 != Layout->Osized)
			return (hd l).t1;
	return 0;
}

# what an object shows of what has come for it, 0 for nothing
objkind(pic: ref Pic): int
{
	ct := lower(pic.ctype);
	if(pic.img != nil || pic.svg != nil)
		return Layout->Oimage;
	if(prefix(ct, "text/html") || prefix(ct, "application/xhtml") || prefix(ct, "text/plain"))
		return Layout->Odoc;
	return 0;
}

# those of them whose data has come, as what it is; whether there are any.  Under plk
objectsgot(p: ref Pg): int
{
	some := 0;
	for(l := newobjects(p); l != nil; l = tl l) {
		(n, u) := hd l;
		if((pic := picof(p, u)) == nil)
			continue;
		if((kind := objkind(pic)) == 0)
			continue;	# its contents, as it is
		p.objects = (n, kind, u) :: p.objects;
		some = 1;
		p.doc.gen++;
		dom->restyle(p.doc, n);
	}
	return some;
}

# The objects of a page whose frames are pages of their own that show a
# document, an SVG's among them, are such frames: each is marked with its
# address, for Browser and the page's scripts to know it by.
objectframes(p: ref Pg)
{
	if(!p.live || (c := p.computed) == nil)
		return;
	objs: list of (int, int, string);
	some := 0;
	for(l := p.objects; l != nil; l = tl l) {
		(n, kind, u) := hd l;
		if(n >= len c.st) {
			objs = hd l :: objs;
			continue;
		}
		if(kind == Layout->Oimage && (pic := picof(p, u)) != nil && pic.svg != nil) {
			kind = Layout->Osvg;
			some = 1;
		}
		objs = (n, kind, u) :: objs;
		if(!shownat(p, n))
			continue;	# (one not shown loads nothing)
		if((kind == Layout->Osvg || kind == Layout->Odoc) && p.doc.attr(n, "\u0000framed") != u && objecturl(p.doc, n) == u) {
			gen := p.doc.gen;
			p.doc.setattr(n, "\u0000framed", u);
			p.doc.gen = gen;	# (it is nothing of how the page looks)
		}
	}
	if(some)
		p.objects = objs;
}

Pg.objstate(p: self ref Pg, n: int): int
{
	if((u := objecturl(p.doc, n)) == nil)
		return 2;
	if(!shownat(p, n))
		return 4;
	if((in := inother(p, n)) != 0)
		return 4 * (in & 1);	# (none of it is asked for; not known)
	objectframes(p);
	case isobject(p, n) {
	Layout->Odoc or Layout->Osvg =>	return 3;
	Layout->Oimage =>
		if(p.live && picof(p, u) == nil)
			return 0;	# (an SVG is a document: not known yet)
		return 1;
	0 =>	;
	* =>	return 1;
	}
	if((pic := picof(p, u)) == nil)
		return 0;
	r := 0;
	plockp(p);
	{
		objectsgot(p);	# (its data had come already, for another)
		objectframes(p);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	case isobject(p, n) {
	Layout->Odoc or Layout->Osvg =>	r = 3;
	0 =>
		if(pic.err != nil)
			r = 2;
	* =>	r = 1;
	}
	return r;
}

# whether an SVG asks for other files, which a picture may not have and
# a document may (external-resource-inline-sheet)
reaches(data: array of byte): int
{
	s := string data;
	if(index(s, "<?xml-stylesheet") >= 0 || index(s, "@import") >= 0)
		return 1;
	for(i := 0; (j := index(s[i:], "url(")) >= 0; ) {
		i += j + 4;
		while(i < len s && (s[i] == ' ' || s[i] == '"' || s[i] == '\''))
			i++;
		if(i < len s && s[i] != '#' && !prefix(s[i:], "data:"))
			return 1;
	}
	return 0;
}

# Images for replaced boxes
curdoc: ref Doc;	# the document whose boxes replacedboxes walks

# what a canvas's box b shows: its bitmap
canvasbits(p: ref Pg, b: ref Box)
{
	id := int b.url[1:];
	for(l := p.bitmaps; l != nil; l = tl l)
		if((hd l).t0 == id)
			b.img = (hd l).t1;
}

# The images the page has, on the boxes that show them.
applypics(p: ref Pg, root: ref Box)
{
	curdoc = p.doc;
	click := !p.allimages && setting("images") == "click";
	for(l := replacedboxes(root, nil); l != nil; l = tl l) {
		b := hd l;
		if(b.url != nil && b.url[0] == 0) {	# a canvas's (layout.b's canvasurl)
			canvasbits(p, b);
			continue;
		}
		pic := picof(p, b.url);
		if(pic == nil && click && b.url != nil && !local(b.url)) {
			# left to be clicked for: its alt text, dimmed and framed
			# (layout.b's paintreplaced), so there is something to click
			if(b.text == nil)
				b.text = "image";
			b.hint = 1;
			continue;
		}
		if(pic == nil || pic.img == nil)
			continue;
		b.img = pic.img;
		k := 1.0;
		if(b.dens > 0.0)
			k = b.dens;
		if(isframe(p, b)) {
			if(pic.svg != nil && p.doc.hasattr(b.node, "\u0000framed"))
				svgdims(b, svgsays(p, b, pic));
			b.text = nil;	# (it is as large as it was made: what its document measures is not the frame's)
			continue;
		}
		b.iw = dpx(int (real pic.nw / k), b.st);	# (natural sizes are in CSS px: see dpx)
		b.ih = dpx(int (real pic.nh / k), b.st);
		if(pic.raw != nil && b.st.imgorient == 1 && (rawok(p.url, pic.url) || p.doc.hasattr(b.node, "crossorigin"))) {
			b.img = pic.raw;	# image-orientation: none
			b.iw = dpx(int (real b.img.r.dx() / k), b.st);
			b.ih = dpx(int (real b.img.r.dy() / k), b.st);
		}
		b.text = nil;
		if(pic.svg != nil) {
			svgdims(b, svgsays(p, b, pic));
		}
	}
}

# the SVG a box is sized by: an object's as its root now is, where a
# script has changed it (dom.js's svgrootsays)
svgsays(p: ref Pg, b: ref Box, pic: ref Pic): array of byte
{
	if((s := p.doc.attr(b.node, "\u0000svg")) != nil)
		return array of byte s;
	return pic.svg;
}

# Each picture's pixels at the size it is shown, not the size it was
# stored at: GitHub's 2272x1520 hero, shown at 1012x677, keeps 2.7M of
# pixels instead of 13.8M.  Boxes keep its natural size (iw, ih); when a
# relayout shows it larger, it is decoded again from its bytes.  The
# size is the one painting would scale it to, by the same scaling, so
# the page looks the same and is not scaled again at each repaint.  An
# image that is also a background keeps every pixel: a background's
# natural size is taken from its image.
fitimages(p: ref Pg, root: ref Box)
{
	curdoc = p.doc;
	boxes := replacedboxes(root, nil);
	bgs := bgurls(p);
	for(l := p.pics; l != nil; l = tl l) {
		pic := hd l;
		if(pic.img == nil || pic.data == nil || pic.raw != nil || member(pic.url, bgs))
			continue;
		(w, h) := (0, 0);
		for(bl := boxes; bl != nil; bl = tl bl) {
			b := hd bl;
			if(b.url != pic.url || b.img == nil)
				continue;
			(dw, dh) := layout->objectbox(b);
			if(b.st.imgrend)
				(w, h) = (pic.nw, pic.nh);	# (its own pixels are what it shows)
			else if(dw > 0 && dh > 0 && dw*dh > w*h)
				(w, h) = (dw, dh);
		}
		if(w == 0)
			continue;	# shown nowhere now: as it is
		if(w >= pic.nw || h >= pic.nh)
			(w, h) = (pic.nw, pic.nh);	# all of it
		img := pic.img;
		if(img.r.dx() == w && img.r.dy() == h)
			continue;
		if(img.r.dx() < w || img.r.dy() < h) {
			# shown larger than it was kept: from its bytes again
			if(pic.anim != nil)
				img = pic.anim.image(pic.frame);
			else
				(img, nil, nil, nil) = decodeimage3(pic.data, pic.ctype, pic.url, w, h);
			if(img == nil)
				continue;
		}
		if(img.r.dx() != w || img.r.dy() != h)
			img = layout->scaleimage(img, w, h);
		if(img == nil)
			continue;
		for(bl = boxes; bl != nil; bl = tl bl)
			if((hd bl).url == pic.url && (hd bl).img == pic.img)
				(hd bl).img = img;
		layout->unscale(pic.img);	# painting kept it, scaled, at the size img now is
		pic.img = img;
		if(bgpage == p)
			layout->setbgimage(pic.url, img);
	}
}

# the URLs the page's styles use as background images
bgurls(p: ref Pg): list of string
{
	urls: list of string;
	c := p.computed;
	if(c == nil)
		return nil;
	svgs := svgin(p.doc);
	for(i := 0; i < len c.st; i++) {
		if(c.st[i] == nil && (!svgs || !drawingnode(p, i)))
			continue;
		if(c.st[i] != nil)
			for(lb := layout->bgurls(c.st[i]); lb != nil; lb = tl lb)
				urls = hd lb :: urls;
		for(lf := drawingurls(p, i); lf != nil; lf = tl lf)
			urls = hd lf :: urls;
		if(c.before != nil && c.before[i] != nil)
			for(la := layout->bgurls(c.before[i]); la != nil; la = tl la)
				urls = hd la :: urls;
		if(c.after != nil && c.after[i] != nil)
			for(lc := layout->bgurls(c.after[i]); lc != nil; lc = tl lc)
				urls = hd lc :: urls;
		for(lp := pseudobgurls(c, i); lp != nil; lp = tl lp)
			urls = hd lp :: urls;
	}
	return urls;
}

# whether d has had any node of SVG: nodes are only ever added
svgseen: (ref Doc, int, int);	# d, those looked at, whether one was

svgin(d: ref Doc): int
{
	(sd, k, r) := svgseen;
	if(sd != d || k > d.n)
		(k, r) = (1, 0);
	for(; k < d.n && !r; k++)
		r = (nd := d.nodes[k]) != nil && nd.ns == Dom->SVG;
	svgseen = (d, k, r);
	return r;
}

# whether node i, though it has no style, may name what is to be fetched (drawingurls)
drawingnode(p: ref Pg, i: int): int
{
	return i > 0 && i < p.doc.n && (nd := p.doc.nodes[i]) != nil && nd.ns == Dom->SVG;
}

# what node i's filter needs fetched: another document's, or, a feImage,
# its picture
drawingurls(p: ref Pg, i: int): list of string
{
	urls: list of string;
	st := p.computed.st[i];
	if(st != nil && (st.filter != nil || st.behind != nil))
		for(lf := layout->filterurls(st); lf != nil; lf = tl lf)
			if(hd lf != nil && (hd lf)[0] != '#')
				urls = cutfragment(hd lf).t0 :: urls;
	if(st != nil && st.clip != nil && st.clip.kind == Style->SHurl && st.clip.d != nil && st.clip.d[0] != '#')
		urls = cutfragment(st.clip.d).t0 :: urls;
	if(st != nil && st.mask != nil && i > 0 && i < p.doc.n && p.doc.nodes[i] != nil && p.doc.nodes[i].ns == Dom->SVG)
		for(j := 0; j < len st.mask; j++)
			if(st.mask[j].img != nil && (mu := layout->bgurl(st.mask[j].img)) != nil && mu[0] != '#')
				urls = mu :: urls;
	if(i > 0 && i < p.doc.n && p.doc.nodes[i] != nil && p.doc.nodes[i].ns == Dom->SVG && (p.doc.nodes[i].name == "feImage" || p.doc.nodes[i].name == "image") && (h := imagehref(p.doc, i)) != nil &&
	   (p.doc.nodes[i].name == "feImage" || !prefix(h, "data:")))
		urls = h :: urls;
	if(i > 0 && i < p.doc.n && p.doc.nodes[i] != nil && p.doc.nodes[i].ns == Dom->SVG && p.doc.nodes[i].name == "use" && (h = imagehref(p.doc, i)) != nil && useable(p.doc, h))
		urls = h :: urls;
	if(i > 0 && i < p.doc.n && p.doc.nodes[i] != nil && p.doc.nodes[i].ns == Dom->SVG && p.doc.nodes[i].kind == Dom->Element)
		for(pd := paintdocs(p.doc, st, i); pd != nil; pd = tl pd)
			urls = hd pd :: urls;
	return urls;
}

# whether a <use> in d may draw what is at u: a document of its own
# origin (SVG 2 §5.6.1), not a data: address
useable(d: ref Doc, u: string): int
{
	o := urlorigin(u);
	return o == urlorigin(d.url) && !prefix(u, "data:") && u != cutfragment(d.url).t0;
}

# what p's <use>s name in the documents that have come, as markup
extdepth := 0;

extuses(p: ref Pg, fresh: list of ref Pic)
{
	d := p.doc;
	if(extdepth >= 4)
		return;
	any := 0;
	for(l := fresh; l != nil; l = tl l)
		any |= (hd l).src != nil;
	if(!any)
		return;
	for(i := 1; i < d.n; i++) {
		nd := d.nodes[i];
		if(nd == nil || nd.kind != Dom->Element || nd.ns != Dom->SVG || nd.name != "use")
			continue;
		h := usehref(d, i);
		if(h == "" || extof(p, h).t0 != "")
			continue;
		(at, id) := cutfragment(h);
		for(l = fresh; l != nil && ((hd l).url != at || (hd l).src == nil); l = tl l)
			;
		if(l == nil)
			continue;
		extdepth++;
		s := "";
		{
			s = extmarkup((hd l).src, at, id);
		} exception {
		"*" =>
			;
		}
		extdepth--;
		if(s != "") {
			p.exts = (h, s) :: p.exts;
			dom->statechanged(d, i);
		}
	}
}

# the address, whole, of what use n draws from another document; ""
usehref(d: ref Doc, n: int): string
{
	h := d.attr(n, "href");
	if(!d.hasattr(n, "href"))
		h = d.attr(n, "xlink:href");
	if(h == "" || h[0] == '#')
		return "";
	return d.encquery(style->resolveurl(d.url, h));
}

# what is at h: the id it is drawn under, and its markup
extof(p: ref Pg, h: string): (string, string)
{
	if(p != nil)
		for(l := p.exts; l != nil; l = tl l)
			if((hd l).t0 == h) {
				(at, id) := cutfragment(h);
				if(id == "")
					id = "_root";
				return (extid(at, id), (hd l).t1);
			}
	return ("", "");
}

# element id of the document data, fetched from at, or its root: styled
# as it is there, the ids of it and of what it refers to made its own
extmarkup(data: array of byte, at, id: string): string
{
	sub := document1(data, "application/xml;charset=utf-8", at, 300, 150, nil, nil, (nil, nil, nil));
	if(id != "")
		sub.target(id);
	if((urls := sub.wanted()) != nil) {
		pics: list of ref Pic;
		for(got := fetchall(at, urls, ACCEPTIMAGE); got != nil; got = tl got)
			pics = picture((hd got).url, (hd got).data, (hd got).ctype, (hd got).err) :: pics;
		sub.install(pics);
	}
	r := "";
	plockp(sub);
	{
		d := sub.doc;
		n := d.root();
		if(id != "")
			n = elementid(d, id);
		if(n != 0 && d.nodes[n].ns == Dom->SVG) {
			(ocur, oview) := (curpg, svgview);
			curpg = sub;
			svgview = viewport(d, d.root(), 300.0, 150.0);
			usebg(sub);
			pst: ref Style->St;
			if((q := d.nodes[n].parent) != 0 && q < len sub.computed.st)
				pst = sub.computed.st[q];
			extview++;
			{
				r = xmlnode(d, sub.computed, n, pst);
			} exception {
			"*" =>
				;
			}
			extview--;
			if(r != "")
				r += svgdefs(d, sub.computed, r);
			(curpg, svgview) = (ocur, oview);
			if(id == "" && (i := index(r, "<svg")) >= 0) {
				if(d.hasattr(n, "id"))
					(r, nil) = (r[0:i+4] + layout->dropattr(r[i+4:], "id").t0, "");
				r = r[0:i+4] + " id=\"_root\"" + r[i+4:];
			}
		}
	} exception {
	"*" =>
		r = "";
	}
	pdone(sub);
	sub.close();
	return reid(r, at);
}

# markup from the document at, its ids and what refers to them renamed
reid(s, at: string): string
{
	keys := array[] of {" id=\"", "href=\"#", "url(#"};
	r := "";
	from := 0;
	for(i := 0; i < len s; i++) {
		if(s[i] != ' ' && s[i] != 'h' && s[i] != 'u')
			continue;
		for(k := 0; k < len keys; k++) {
			e := i + len keys[k];
			if(e < len s && s[i:e] == keys[k]) {
				if(!prefix(s[e:], "_ext"))
					r += s[from:e] + extid(at, "");
				else
					r += s[from:e];
				from = e;
				i = e - 1;
				break;
			}
		}
	}
	return r + s[from:];
}

# the picture a feImage names, but for an element of the document; ""
imagehref(d: ref Doc, i: int): string
{
	h := d.attr(i, "href");
	if(h == nil)
		h = d.attr(i, "xlink:href");
	if(h == nil || h[0] == '#')
		return "";
	return cutfragment(d.encquery(style->resolveurl(d.url, h))).t0;
}

# whether image-orientation: none turns the picture at u, for the page at
# from: it would say what is in another origin's file, which the page may
# not read (Images 3 §5.3)
rawok(from, u: string): int
{
	if(hasmods(u))
		return 1;	# (fetched with leave)
	o := urlorigin(u);
	return o == nil || !prefix(o, "http") || o == urlorigin(from);
}

# the picture an SVG image or feImage, node n, names, as a data: URL
# an SVG image's data: address that names a view of it, as that view of
# it whole; nil if it is no such
viewdata(u: string): string
{
	if(!prefix(u, "data:image/svg+xml"))
		return nil;
	for(i := len u - 1; i >= 0 && u[i] != '#'; i--)
		if(u[i] == '>' || u[i] == '"')
			return nil;
	if(i < 0)
		return nil;
	(b, nil, nil) := dataurl(u[0:i]);
	if(b == nil)
		return nil;
	return "data:image/svg+xml;base64," + base64->enc(svgfragment(b, unpct(u[i+1:])));
}

hrefdata(d: ref Doc, n, raw: int): string
{
	pic := picof(curpg, imagehref(d, n));
	if(pic == nil)
		return "";
	if(pic.svg != nil)
		return "data:image/svg+xml;base64," + base64->enc(pic.svg);
	if(raw && pic.raw != nil && rawok(d.url, pic.url))
		return asdata(pic.raw);
	if(pic.data != nil)
		return canvasimage(pic.data, pic.ctype, pic.url, 0);
	if(pic.img != nil)
		return asdata(pic.img);
	return "";
}

# the background images of node i's ::first-letter, ::first-line and
# ::details-content (background-image-007)
pseudobgurls(c: ref Style->Computed, i: int): list of string
{
	r: list of string;
	if(c.firstletter != nil && i < len c.firstletter && c.firstletter[i] != nil)
		r = cat(layout->bgurls(c.firstletter[i]), r);
	if(c.marker != nil && c.marker[i] != nil && c.marker[i].cset & 4)
		r = cat(layout->bgurls(c.marker[i]), r);
	if(c.firstline != nil && i < len c.firstline && c.firstline[i] != nil)
		r = cat(layout->bgurls(c.firstline[i]), r);
	if(c.dcontent != nil && i < len c.dcontent && c.dcontent[i] != nil)
		r = cat(layout->bgurls(c.dcontent[i]), r);
	return r;
}

cat(a, b: list of string): list of string
{
	for(; a != nil; a = tl a)
		b = hd a :: b;
	return b;
}

member(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

# An SVG image's intrinsic size is its root element's (SVG 2 §8.6):
# each dimension it has and its ratio.  Shown by <object>, it is a
# document whose root's percentage dimensions, and omitted ones (100%),
# are of the box it fills (replaced-intrinsic-001); as an image, a
# percentage is no dimension at all (CSS Images 3 §4.1).
svgdims(b: ref Box, data: array of byte)
{
	(iw, ih, ratio, nil, nil) := layout->svgintrinsic(data);	# (a percentage is no size: an object of it is 300 by 150)
	b.svg = 1;
	b.iw = 0;
	b.ih = 0;
	k := 1.0;	# (a srcset's: what the image says, by its density)
	if(b.dens > 0.0)
		k = b.dens;
	# a dimension of 0 is one: -1 (0 is none)
	if(iw > 0)
		b.iw = max(dpx(int (real iw / k), b.st), 1);
	else if(iw == 0)
		b.iw = -1;
	if(ih > 0)
		b.ih = max(dpx(int (real ih / k), b.st), 1);
	else if(ih == 0 && !(iw > 0 && ratio > 0.0))
		b.ih = -1;
	# (a height of 0 beside a width and a ratio gives way to them, as
	# a width of 0 does not: grid-item-aspect-ratio-stretch-3 and -4)
	b.iratio = ratio;
}

# Inline <svg>: the subtree as markup, rendered at the box's size.
# Inline svgs drawn, by their markup: what svgmarkup makes holds all the
# drawing depends on (the subtree, its sizes and the colours the page's
# styles give it), so the same markup draws the same picture.  Pages
# repeat their icons: Spiegel's front page drew 402 svgs, 3 ms each,
# most of them a few icons again and again.
Nsvgbucket: con 251;
Maxsvgcache: con 1024;
Maxsvgpix: con 8*1024*1024;	# held in a cache at once, 32 MB; a larger one is not kept
svgcache: array of list of (string, ref Image);
nsvgcache := 0;
svgpix := 0;

# the document, and its generation, the inline svgs were last drawn for
svgdoc: ref Dom->Doc;
svgdocgen := -1;

svgdrawn(markup: string): ref Image
{
	h := 0;
	for(i := 0; i < len markup; i++)
		h = h * 31 + markup[i];
	h = (h & 16r7FFFFFFF) % Nsvgbucket;
	if(svgcache == nil || nsvgcache >= Maxsvgcache) {
		svgcache = array[Nsvgbucket] of list of (string, ref Image);
		nsvgcache = svgpix = 0;
	}
	for(l := svgcache[h]; l != nil; l = tl l)
		if((hd l).t0 == markup)
			return (hd l).t1;
	img := decodeimage(array of byte markup, "image/svg+xml", nil);
	# (by size too: a few drawn as large as can be were most of a
	# board's image memory, kept for good)
	if(img != nil && (n := img.r.dx() * img.r.dy()) <= Maxsvgpix) {
		if(svgpix + n > Maxsvgpix) {
			svgcache = array[Nsvgbucket] of list of (string, ref Image);
			nsvgcache = svgpix = 0;
		}
		svgpix += n;
		svgcache[h] = (markup, img) :: svgcache[h];
		nsvgcache++;
	}
	return img;
}

# what the <mask>s and <clipPath>s b's style names give over its border
# box, each drawn as an svg of that size: a black or white rectangle
# masked or clipped by it, whose alpha is the coverage
elmasks(p: ref Pg, b: ref Box)
{
	st := b.st;
	b.masks = nil;
	if(st.clip != nil && st.clip.kind == Style->SHurl)
		elmask(p, b, st.clip.d, "clipPath", "");
	for(i := 0; i < len st.mask; i++)
		if(st.mask[i].img != nil && (u := layout->bgurl(st.mask[i].img)) != nil)
			elmask(p, b, u, "mask", maskmode(st.mask[i].mode));
}

# the SVG documents that hold the filters b's style names: another's as
# it was fetched, or one of this document's <filter>s and what it refers to
elfilters(p: ref Pg, b: ref Box)
{
	b.filters = nil;
	filterback = b.st.behind != nil && b.st.filter == nil;
	for(l := layout->filterurls(b.st); l != nil; l = tl l) {
		u := hd l;
		if(u == nil)
			continue;
		if(u[0] != '#') {
			(at, nil) := cutfragment(u);
			if((pic := picof(p, at)) != nil && pic.svg != nil)
				b.filters = (u, pic.svg) :: b.filters;
			continue;
		}
		n := elementid(p.doc, u[1:]);
		if(n == 0 || p.doc.nodes[n].name != "filter" || p.doc.nodes[n].ns != Dom->SVG)
			continue;
		curpg = p;
		b.filters = (u, array of byte ("<svg xmlns=\"http://www.w3.org/2000/svg\">" + svgdefs(p.doc, p.computed, "url(" + u + ")") + "</svg>")) :: b.filters;
	}
}

filterback := 0;	# the filter is a backdrop's: in sRGB unless it says, as Blink has it (backdrop-filter-reference-filter)
curpg: ref Pg;	# whose pictures a filter's feImages are

# u without its fragment, and that; a url()'s modifiers (hasmods) stay
# with what is fetched
cutfragment(u: string): (string, string)
{
	for(i := 0; i < len u && u[i] != 1; i++)
		if(u[i] == '#') {
			for(j := i; j < len u && u[j] != 1; j++)
				;
			return (u[0:i] + u[j:], u[i+1:j]);
		}
	return (u, nil);
}

# a <filter>, or a primitive or a light in one, as xmlnode writes it: what
# the page's styles give it, its colours made plain, what it inherits,
# and feImage's picture in it
filternode(d: ref Doc, cs: ref Style->Computed, n: int): string
{
	nd := d.nodes[n];
	st: ref Style->St;
	if(cs != nil && n < len cs.st)
		st = cs.st[n];
	s := "<" + nd.name;
	at := nd.attrs;
	if(st != nil)
		for(l := st.svgp; l != nil; l = tl l)
			at = hd l :: at;
	if(nd.name == "filter") {
		names := array[] of {"color-interpolation-filters", "font-size"};
		for(i := 0; i < len names; i++)
			for(q := nd.parent; q != 0 && d.attr(n, names[i]) == nil; q = d.nodes[q].parent)
				if((v := d.attr(q, names[i])) != nil || q < len cs.st && cs.st[q] != nil && (v = svgprop(d, cs, q, names[i])) != nil) {
					at = (names[i], v) :: at;
					break;
				}
		if(filterback && d.attr(n, names[0]) == nil)
			at = (names[0], "sRGB") :: at;
	}
	done: list of string;
	for(; at != nil; at = tl at) {
		(k, v) := hd at;
		if(k == "style" || member(k, done))
			continue;
		done = k :: done;
		case k {
		"flood-color" or "lighting-color" =>
			t := css->tokenize(attrvars(v, st));
			if(index(lower(v), "currentcolor") >= 0)
				s += " data-taint=\"1\"";
			cur := 16rFF;
			if(st != nil)
				cur = st.color;
			if(len t > 0 && (c := style->exactcolour(t[0], cur)) != nil) {
				x := style->pixelcolour(c);
				v = sys->sprint("#%.6x%.2x", x >> 8 & 16rFFFFFF, x & 255);
			}
		"href" or "xlink:href" =>
			if(nd.name == "feImage" && len v > 0 && v[0] != '#' && curpg != nil)
				v = hrefdata(d, n, 0);
		}
		s += " " + k + "=\"" + xmlesc(attrvars(v, st)) + "\"";
	}
	if(nd.first == 0)
		return s + "/>";
	s += ">";
	for(c := nd.first; c != 0; c = d.nodes[c].next)
		if(d.nodes[c].kind == Dom->Element)
			s += filternode(d, cs, c);
	return s + "</" + nd.name + ">";
}

# a filter property as text, for a drawing: lengths in its own px
filtertext(fl: array of Style->Filt, st: ref Style->St): string
{
	names := array[] of {"blur", "brightness", "contrast", "grayscale", "hue-rotate", "invert", "opacity", "saturate", "sepia"};
	s := "";
	z := zdpr(st);
	for(i := 0; i < len fl; i++) {
		f := fl[i];
		if(i > 0)
			s += " ";
		case f.op {
		Style->Furl =>
			(at, id) := cutfragment(f.u);
			if(at != nil && id != nil)
				s += "url(#" + extid(at, id) + ")";
			else
				s += "url(" + f.u + ")";
		Style->Fshadow =>
			c := f.color;
			if(c == Style->Ccurrent)
				c = st.color;
			s += sys->sprint("drop-shadow(%gpx %gpx %gpx #%.6x%.2x)", f.x/z, f.y/z, f.v/z, c >> 8 & 16rFFFFFF, c & 255);
		Style->Fblur =>
			s += sys->sprint("blur(%gpx)", f.v/z);
		Style->Fhuerotate =>
			s += sys->sprint("hue-rotate(%gdeg)", f.v * 180.0 / Math->Pi);
		* =>
			s += names[f.op] + sys->sprint("(%g)", f.v);
		}
	}
	return s;
}

# the filters of fl that are other documents', to copy into a drawing
otherfilters(fl: array of Style->Filt): string
{
	r := "";
	for(i := 0; i < len fl && curpg != nil; i++) {
		if(fl[i].op != Style->Furl)
			continue;
		(at, id) := cutfragment(fl[i].u);
		if(at == nil || id == nil || (pic := picof(curpg, at)) == nil || pic.svg == nil)
			continue;
		s := string pic.svg;
		for(o := 0; (j := index(s[o:], "<filter")) >= 0; ) {
			j += o;
			e := index(s[j:], "</filter>");
			g := index(s[j:], ">");
			if(e < 0 || g < 0)
				break;
			e += j;
			tag := s[j:j+g];
			for(q := 0; q < 2; q++) {
				a := " id=" + "\"'"[q:q+1] + id + "\"'"[q:q+1];
				if((k := index(tag, a)) >= 0)
					r += tag[0:k] + " id=\"" + extid(at, id) + "\"" + tag[k+len a:] + s[j+g:e] + "</filter>";
			}
			o = e + 9;
		}
	}
	return r;
}

# the id another document's filter goes by in a drawing it is copied into
extid(url, id: string): string
{
	return "_ext" + string idhash(url) + "_" + id;
}

# mask-mode, where it overrides a <mask>'s own mask-type (Masking 1 §6.2)
maskmode(m: int): string
{
	case m {
	Style->MMalpha =>
		return " data-mask-mode=\"alpha\"";
	Style->MMluminance =>
		return " data-mask-mode=\"luminance\"";
	}
	return "";
}

# the <mask> or <clipPath> u names in another document that has been
# fetched: its id in a drawing, and that document's content for it
extmask(p: ref Pg, u, name: string): (string, string)
{
	(at, id) := cutfragment(u);
	if(p == nil || at == nil || id == nil)
		return (nil, nil);
	if((pic := picof(p, at)) == nil || pic.svg == nil)
		pic = picof(p, u);
	if(pic == nil || pic.svg == nil)
		return (nil, nil);
	s := string pic.svg;
	if((i := index(s, "<svg")) > 0)
		s = s[i:];
	for(q := 0; q < 2; q++) {
		a := "id=" + "\"'"[q:q+1] + id + "\"'"[q:q+1];
		for(o := 0; (k := index(s[o:], a)) >= 0; o = k + 1) {
			k += o;
			for(t := k; t > 0 && s[t] != '<' && s[t] != '>'; t--)
				;
			e := t + 1 + len name;
			if(s[t] != '<' || e >= k || s[t+1:e] != name || k > 0 && s[k-1] != ' ' && s[k-1] != '\n' && s[k-1] != '\t')
				continue;
			x := extid(at, id);
			return (x, "<defs data-own=\"1\">" + s[0:k] + "id=\"" + x + "\"" + s[k+len a:] + "</defs>");
		}
	}
	return (nil, nil);
}

elmask(p: ref Pg, b: ref Box, u, name, mode: string)
{
	if(u == nil || b.w <= 0 || b.h <= 0)
		return;
	ext := "";
	key := u;
	if(u[0] != '#') {
		(id, x) := extmask(p, u, name);
		if(id == nil)
			return;
		ext = x;
		u = "#" + id;
	} else {
		n := elementid(p.doc, u[1:]);
		if(n == 0 || p.doc.nodes[n].name != name || p.doc.nodes[n].ns != Dom->SVG)
			return;
	}
	z := zdpr(b.st);
	(w, h) := (real b.w / z, real b.h / z);
	r := layout->maskbounds(b);	# (what of b is outside its border box is masked too: mask-image-3f)
	prop := "mask";
	if(name == "clipPath")
		prop = "clip-path";
	oview := svgview;
	svgview = (w, h);
	body := sys->sprint("<rect x=\"%g\" y=\"%g\" width=\"%g\" height=\"%g\" fill=\"#fff\" data-bbox=\"0 0 %g %g\"%s %s=\"url(%s)\"/>",
		real r.min.x / z, real r.min.y / z, real r.dx() / z, real r.dy() / z, w, h, mode, prop, xmlesc(u));
	defs := ext;
	if(ext == "")
		defs = svgdefs(p.doc, p.computed, body);
	svgview = oview;
	img := svgdrawn(sys->sprint("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\" viewBox=\"%g %g %g %g\">",
		r.dx(), r.dy(), real r.min.x / z, real r.min.y / z, real r.dx() / z, real r.dy() / z) + body + defs + "</svg>");
	if(img != nil && !r.min.eq(img.r.min) && (at := display.newimage(r, Draw->RGBA32, 0, Draw->Transparent)) != nil) {
		at.draw(r, img, nil, img.r.min);
		img = at;
	}
	if(img != nil)
		b.masks = (key, img) :: b.masks;
}

# what b's style names of the document's masks, clip paths and filters
eleffects(p: ref Pg, b: ref Box)
{
	if(b.st == nil)
		return;
	if(b.st.mask != nil || b.st.clip != nil)
		elmasks(p, b);
	if(b.st.filter != nil || b.st.behind != nil)
		elfilters(p, b);
}

# the same for the inline boxes in b's lines, which Layout->inner leaves out
spaneffects(p: ref Pg, b: ref Box)
{
	for(i := 0; i < len b.kids; i++)
		if(b.kids[i].kind == Layout->Kinline) {
			eleffects(p, b.kids[i]);
			spaneffects(p, b.kids[i]);
		}
}

inlinesvg(p: ref Pg, b: ref Box)
{
	eleffects(p, b);
	if(b.lines != nil)
		spaneffects(p, b);
	curpg = p;
	filterback = 0;
	if(b.kind == Layout->Kreplaced && b.url == nil && b.node != 0) {
		nd := p.doc.nodes[b.node];
		if(nd.ns == Dom->SVG && nd.name == "svg") {
			w := b.w - b.bl - b.br - b.pl - b.pr;
			h := b.h - b.bt - b.bb - b.pt - b.pb;
			# (drawn past its box where what overflows it shows)
			(ex, ey) := layout->svgext(b);
			if(w > 0 && h > 0 && (b.img == nil || b.img.r.dx() != w + 2*ex || b.img.r.dy() != h + 2*ey))
				b.img = svgdrawn(svgmarkup(p.doc, p.computed, b.node, w, h, ex, ey, b.st));
		}
	} else if(b.kind == Layout->Kreplaced && b.url != nil && b.img != nil) {
		# an SVG image: drawn at the size it is shown (by object-fit), not scaled
		(w, h) := layout->objectbox(b);
		if(w > 0 && h > 0 && (b.img.r.dx() != w || b.img.r.dy() != h || b.st.dark || zdpr(b.st) != 1.0))
			if((pic := picof(p, b.url)) != nil && pic.svg != nil)
				if((img := svgsized(pic, w, h, b.st.dark, zdpr(b.st))) != nil)
					b.img = img;
	}
	for(l := layout->inner(b); l != nil; l = tl l)
		inlinesvg(p, hd l);
}

# An SVG image drawn at w by h: each size drawn kept, as each rebuild
# starts again from its natural size (go.dev's icons and logos, drawn
# again at every rebuild: 100 ms each)
Sized: adt {
	pic:	ref Pic;
	w, h:	int;
	img:	ref Image;
	dark:	int;
	zoom:	real;
};
sized: list of ref Sized;
Nsized: con 256;

svgsized(pic: ref Pic, w, h, dark: int, zoom: real): ref Image
{
	for(l := sized; l != nil; l = tl l)
		if((hd l).pic == pic && (hd l).w == w && (hd l).h == h && (hd l).dark == dark && (hd l).zoom == zoom)
			return (hd l).img;
	data := pic.svg;
	if(dark && (dd := layout->darksvg(data)) != nil)
		data = dd;
	(data, nil) = layout->svgstrokes(data, zoom);
	img := decodeimage(layout->svgresize(data, w, h), "image/svg+xml", nil);
	if(img == nil)
		return nil;
	# newest first, the oldest let go
	keep: list of ref Sized;
	n := 1;
	pix := img.r.dx() * img.r.dy();
	if(pix > Maxsvgpix)
		return img;
	for(l = sized; l != nil && n < Nsized; l = tl l) {
		pix += (hd l).img.r.dx() * (hd l).img.r.dy();
		if(pix > Maxsvgpix)
			break;
		keep = hd l :: keep;
		n++;
	}
	sized = nil;
	for(; keep != nil; keep = tl keep)
		sized = hd keep :: sized;
	sized = ref Sized(pic, w, h, img, dark, zoom) :: sized;
	return img;
}

# Inline <svg>s drawn already, by node, to keep across a rebuild (by
# node: a box looked each up in a list, go.dev's icons 34 ms a rebuild);
# whether there are any
inlinesvgs(p: ref Pg, b: ref Box, imgs: array of ref Image): int
{
	any := 0;
	if(b.kind == Layout->Kreplaced && b.url == nil && b.node != 0 && b.node < len imgs && b.img != nil && p.doc.nodes[b.node].ns == Dom->SVG) {
		imgs[b.node] = b.img;
		any = 1;
	}
	for(l := layout->inner(b); l != nil; l = tl l)
		any |= inlinesvgs(p, hd l, imgs);
	return any;
}

carrysvgs(p: ref Pg, imgs: array of ref Image, b: ref Box)
{
	if(b.kind == Layout->Kreplaced && b.url == nil && b.node != 0 && b.node < len imgs && b.img == nil)
		b.img = imgs[b.node];
	for(l := layout->inner(b); l != nil; l = tl l)
		carrysvgs(p, imgs, hd l);
}

svgmarkup(d: ref Doc, cs: ref Style->Computed, n, w, h, ex, ey: int, st: ref Style->St): string
{
	s := "<svg xmlns=\"http://www.w3.org/2000/svg\" data-page=\"1\"";
	s += sys->sprint(" width=\"%d\" height=\"%d\"", w + 2*ex, h + 2*ey);
	if(ex != 0 || ey != 0) {
		# its edges moved out (svgext): the view box as much larger,
		# about its middle
		(vx, vy, vw, vh) := (0.0, 0.0, real w / zdpr(st), real h / zdpr(st));
		if((v := d.attr(n, "viewBox")) != nil) {
			(k, l) := sys->tokenize(v, " ,\t\r\n");
			if(k == 4)
				(vx, vy, vw, vh) = (real hd l, real hd tl l, real hd tl tl l, real hd tl tl tl l);
		}
		if(vw > 0.0 && vh > 0.0) {
			z := real w / vw;
			if(real h / vh < z)
				z = real h / vh;
			(nw, nh) := (real (w + 2*ex) / z, real (h + 2*ey) / z);
			s += sys->sprint(" viewBox=\"%g %g %g %g\" data-view=\"%g %g\"", vx + (vw - nw)/2.0, vy + (vh - nh)/2.0, nw, nh, vw, vh);	# (percentages are of the view it was)
		}
	}
	# what CSS gives the svg element: its color (currentColor) and a
	# fill or stroke a stylesheet set, which wins over its attributes
	# and passes down to what it holds (an icon's svg { fill:
	# currentColor }); rules aimed at the shapes inside, below
	css := sys->sprint("color:#%.6x", (st.color >> 8) & 16rFFFFFF);
	if(st.svgfill != nil)
		css += ";fill:" + st.svgfill;
	if(st.svgstroke != nil)
		css += ";stroke:" + st.svgstroke;
	if(st.visibility != Style->Vvisible)
		css += ";visibility:hidden";
	vb := 0;
	for(a := d.nodes[n].attrs; a != nil; a = tl a) {
		(k, v) := hd a;
		if(k == nil || k[0] == 0)
			continue;	# (the browser's own, no XML name)
		case k {
		"width" or "height" or "xmlns" or "transform" or "transform-origin" or "clip-path" or "filter" =>
			continue;	# (its own transform is its box's)
		"style" =>
			css += ";" + v;	# its own style attribute still has the last word
			continue;
		"viewBox" =>
			vb = 1;
			if(ex != 0 || ey != 0)
				continue;
		}
		s += " " + k + "=\"" + xmlesc(attrvars(v, st)) + "\"";
	}
	for(q := d.nodes[n].parent; q != 0 && cs != nil && q < len cs.st; q = d.nodes[q].parent)
		if(cs.st[q] != nil && d.nodes[q].ns != Dom->SVG)
			for(il := cs.st[q].svgp; il != nil; il = tl il) {
				# what an element round it hands down
				nm := (hd il).t0;
				if(!prefix(nm, "stroke-") && nm != "fill-opacity" && nm != "fill-rule" && nm != "clip-rule" && nm != "text-anchor" &&
				   nm != "paint-order" && nm != "color-interpolation-filters")
					continue;
				if(d.attr(n, nm) == nil && index(css, ";" + nm + ":") < 0)
					css += ";" + nm + ":" + (hd il).t1;
			}
	for(pl := st.svgp; pl != nil; pl = tl pl)
		if((hd pl).t0 != "d")
			css += ";" + (hd pl).t0 + ":" + (hd pl).t1;
	s += " style=\"" + xmlesc(css + ";filter:none;background-color:transparent") + "\"";	# (its own filter and background are its box's)
	# without a viewBox its units are px, whatever its size
	if(!vb && ex == 0 && ey == 0 && zdpr(st) != 1.0)
		s += sys->sprint(" viewBox=\"0 0 %g %g\"", real w / zdpr(st), real h / zdpr(st));
	s += ">";
	body := "";
	oview := svgview;
	(uw, uh) := (real w / zdpr(st), real h / zdpr(st));
	svgview = (uw, uh);
	if(vb || d.attr(n, "viewBox") != nil)
		svgview = viewport(d, n, uw, uh);
	for(c := d.nodes[n].first; c != 0; c = d.nodes[c].next)
		body += xmlnode(d, cs, c, st);
	svgview = oview;
	body += svgdefs(d, cs, body);
	if((pan := d.attr(n, "\u0000svgpan")) != nil) {
		(pk, pv) := sys->tokenize(pan, " ");
		if(pk == 3)
			body = sys->sprint("<g transform=\"matrix(%s 0 0 %s %s %s)\">", hd pv, hd pv, hd tl pv, hd tl tl pv) + body + "</g>";
	}
	return s + body + "</svg>";
}

# the nearest viewport of what is being written: its width and height
# in its own units
svgview: (real, real);
extview := 0;	# what is written is for another document, whose viewport is not known here

# element n's bounding box in its own units (SVG 2 §4.6.4, getBBox): x,
# y, width, height; nil for what is not drawn
Pg.svgbox(p: self ref Pg, n: int): array of real
{
	d := p.doc;
	if(n <= 0 || n >= d.n || d.nodes[n].ns != Dom->SVG || p.computed == nil)
		return nil;
	v := d.nodes[n].parent;
	while(v != 0 && (d.nodes[v].ns != Dom->SVG || d.nodes[v].name != "svg"))
		v = d.nodes[v].parent;
	(w, h) := (300.0, 150.0);
	if(v != 0) {
		for(o := v; o != 0; o = d.nodes[o].parent)
			if((l := p.boxes(o)) != nil) {
				z := zdpr((hd l).st);
				(w, h) = (real (hd l).w / z, real (hd l).h / z);
				break;
			}
		(w, h) = viewport(d, v, w, h);
	}
	plockp(p);
	(ocur, oview) := (curpg, svgview);
	b: array of real;
	{
		curpg = p;
		svgview = (w, h);
		b = svgbbox(d, p.computed, n, 0);
	} exception {
	"*" =>
		;
	}
	(curpg, svgview) = (ocur, oview);
	pdone(p);
	if(b == nil)
		return nil;
	return array[] of {b[0], b[1], b[2] - b[0], b[3] - b[1]};
}

# the width and height a percentage of the transform of n, in an svg, is
# of: its own box's or the viewport's (Transforms 1 8); nil for an svg
# that is a box of the page
Pg.svgrefbox(p: self ref Pg, n: int, st: ref Style->St): array of real
{
	d := p.doc;
	v := d.nodes[n].parent;
	while(v != 0 && (d.nodes[v].ns != Dom->SVG || d.nodes[v].name != "svg"))
		v = d.nodes[v].parent;
	if(v == 0)
		return nil;
	case st.tbox {
	Style->SBfill or Style->SBstroke or Style->SBcontent or Style->SBborder =>
		if((b := p.svgbox(n)) == nil)
			return nil;
		return b[2:4];
	}
	(w, h) := (300.0, 150.0);
	for(o := v; o != 0; o = d.nodes[o].parent)
		if((l := p.boxes(o)) != nil) {
			z := zdpr((hd l).st);
			(w, h) = (real (hd l).w / z, real (hd l).h / z);
			break;
		}
	(w, h) = viewport(d, v, w, h);
	return array[] of {w, h};
}

Pg.nodeat(p: self ref Pg, x, y: int): int
{
	n := 0;
	p.take();
	{
		n = nodeat1(p, x, y);
	} exception e {
	"*" =>
		p.give();
		raise e;
	}
	p.give();
	return n;
}

Pg.nodesat(p: self ref Pg, x, y: int): list of int
{
	l, r: list of int;
	p.take();
	{
		layout->passhit(0);
		n: int;
		b: ref Box;
		for(i := 0; i < 1000; i++) {
			(n, b) = boxclipped(p, x, y);
			if(i > 0 && b == nil)
				break;
			under := n :: nil;
			if(b != nil && b.kind == Layout->Kreplaced && n == b.node && n > 0 && n < p.doc.n)
				under = pictured(p, n, b, 1);	# (each shape of an svg there: elementsFromPoint-svg)
			for(; under != nil; under = tl under)
				if(hd under > 0 && (l == nil || hd l != hd under))
					l = hd under :: l;
			layout->passhit(1);
		}
		layout->passhit(0);
	} exception e {
	"*" =>
		layout->passhit(0);
		p.give();
		raise e;
	}
	p.give();
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# what is at x, y, the clip paths of the document's that are on it and
# what it is in drawn first, where no paint has yet
boxclipped(p: ref Pg, x, y: int): (int, ref Box)
{
	n: int;
	b: ref Box;
	for(i := 0; i < 16; i++) {
		(n, b) = layout->boxat(p.root, Point(x, y));
		new := 0;
		if(p.undrawn)
			for(q := b; q != nil; ) {
				if(q.st != nil && q.st.clip != nil && q.st.clip.kind == Style->SHurl && q.masks == nil) {
					elmasks(p, q);
					new |= q.masks != nil;
				}
				if(q.parent == nil)
					q = q.shell;
				else
					q = q.parent;
			}
		if(!new)
			break;
	}
	return (n, b);
}

nodeat1(p: ref Pg, x, y: int): int
{
	(n, b) := boxclipped(p, x, y);
	if(b == nil || b.kind != Layout->Kreplaced || n != b.node || n <= 0 || n >= p.doc.n)
		return n;
	return hd pictured(p, n, b, 0);
}

# what was hit in a picture, n's, where boxat last found its box b: an
# image map's area or the shape in an svg, else the picture; with all,
# every shape there, the topmost first, and then the picture
pictured(p: ref Pg, n: int, b: ref Box, all: int): list of int
{
	d := p.doc;
	if(d.nodes[n].ns == Dom->HTML &&
	   d.nodes[n].tag == Dom->Timg && d.hasattr(n, "usemap")) {
		o := layout->hitoff();
		z := zdpr(b.st);
		a := mapped(d, d.attr(n, "usemap"), real (o.x - b.bl - b.pl) / z, real (o.y - b.bt - b.pt) / z,
			real (b.w - b.bl - b.pl - b.pr - b.br) / z, real (b.h - b.bt - b.pt - b.pb - b.bb) / z);
		if(a > 0)
			return a :: nil;
		return n :: nil;
	}
	if(d.nodes[n].ns != Dom->SVG || d.nodes[n].name != "svg" || p.computed == nil)
		return n :: nil;
	o := layout->hitoff();
	z := zdpr(b.st);
	(px, py) := (real (o.x - b.bl - b.pl) / z, real (o.y - b.bt - b.pt) / z);
	(w, h) := (real (b.w - b.bl - b.pl - b.pr - b.br) / z, real (b.h - b.bt - b.pt - b.pb - b.bb) / z);
	(ocur, oview) := (curpg, svgview);
	r := 0;
	(svgall, svghits, svggeom) = (all, nil, 0);
	{
		curpg = p;
		svgview = viewport(d, n, w, h);
		(ux, uy) := inview(d, n, px, py, w, h);
		(vx, vy) := inview(d, n, px + 1.0, py + 1.0, w, h);
		(px, py) = (ux, uy);
		svghitk = 1.0;
		if((vx - ux) * (vy - uy) > 0.0)
			svghitk = 1.0 / math->sqrt((vx - ux) * (vy - uy));
		r = svgunder(d, p.computed, n, px, py, 0);
	} exception {
	"*" =>
		;
	}
	(curpg, svgview) = (ocur, oview);
	l := n :: nil;
	if(r > 0)
		l = r :: l;
	for(; svghits != nil; svghits = tl svghits)
		l = hd svghits :: l;
	svgall = 0;
	return l;
}
svgall := 0;	# every shape at the point is wanted
svghits: list of int;	# those found, the last first

# the <area> of the image map called name (#name) at x, y of an image w
# by h (HTML 4.8.14.2), the first of them; 0 for none
mapped(d: ref Doc, name: string, x, y, w, h: real): int
{
	for(i := 0; i < len name && name[i] != '#'; i++)
		;
	if(++i >= len name || x < 0.0 || y < 0.0 || x >= w || y >= h)
		return 0;
	name = name[i:];
	top := d.root();
	map := 0;
	for(m := top; m > 0; m = nextnode(d, m, top))
		if(d.nodes[m].kind == Dom->Element && d.nodes[m].tag == Dom->Tmap && d.nodes[m].ns == Dom->HTML &&
		   (d.attr(m, "name") == name || d.attr(m, "id") == name)) {
			map = m;
			break;
		}
	if(map == 0)
		return 0;
	for(m = nextnode(d, map, map); m > 0; m = nextnode(d, m, map))
		if(d.nodes[m].kind == Dom->Element && d.nodes[m].tag == Dom->Tarea && d.nodes[m].ns == Dom->HTML &&
		   inarea(lower(d.attr(m, "shape")), coords(d.attr(m, "coords")), x, y))
			return m;
	return 0;
}

# the node after n in the tree under top; 0 past its end
nextnode(d: ref Doc, n, top: int): int
{
	if(d.nodes[n].first != 0)
		return d.nodes[n].first;
	for(; n != top && n != 0; n = d.nodes[n].parent)
		if(d.nodes[n].next != 0)
			return d.nodes[n].next;
	return 0;
}

inarea(shape: string, c: array of real, x, y: real): int
{
	case shape {
	"default" =>
		return 1;
	"circle" or "circ" =>
		if(len c < 3 || c[2] <= 0.0)
			return 0;
		return (x - c[0])*(x - c[0]) + (y - c[1])*(y - c[1]) <= c[2]*c[2];
	"poly" or "polygon" =>
		if(len c < 6)
			return 0;
		n := len c & ~1;
		in := 0;	# (even-odd)
		j := n - 2;
		for(i := 0; i < n; i += 2) {
			(ex, ey) := (c[j] - c[i], c[j+1] - c[i+1]);
			(qx, qy) := (x - c[i], y - c[i+1]);
			if(ex*qy == ey*qx && ex*qx + ey*qy >= 0.0 && ex*qx + ey*qy <= ex*ex + ey*ey)
				return 1;	# on its edge
			if((c[i+1] > y) != (c[j+1] > y) && x < (c[j] - c[i]) * (y - c[i+1]) / (c[j+1] - c[i+1]) + c[i])
				in = !in;
			j = i;
		}
		return in;
	}
	if(len c < 4)
		return 0;
	(x0, y0, x1, y1) := (c[0], c[1], c[2], c[3]);
	if(x0 > x1)
		(x0, x1) = (x1, x0);
	if(y0 > y1)
		(y0, y1) = (y1, y0);
	return x >= x0 && x < x1 && y >= y0 && y < y1;
}

# a list of numbers as coords has it, forgiving most things (HTML 2.4.4.5)
coords(s: string): array of real
{
	l: list of real;
	n := 0;
	i := 0;
	while(i < len s && comsep(s[i]))
		i++;
	while(i < len s) {
		while(i < len s && !comsep(s[i]) && s[i] != '.' && s[i] != '-' && !(s[i] >= '0' && s[i] <= '9'))
			i++;
		j := i;
		if(j < len s && s[j] == '-')
			j++;
		while(j < len s && s[j] >= '0' && s[j] <= '9')
			j++;
		if(j < len s && s[j] == '.')
			for(j++; j < len s && s[j] >= '0' && s[j] <= '9'; j++)
				;
		if(j > i && j < len s && (s[j] == 'e' || s[j] == 'E')) {
			k := j + 1;
			if(k < len s && (s[k] == '-' || s[k] == '+'))
				k++;
			if(k < len s && s[k] >= '0' && s[k] <= '9')
				for(j = k; j < len s && j < k + 3 && s[j] >= '0' && s[j] <= '9'; j++)
					;
		}
		l = real s[i:j] :: l;	# (of what is no number, 0)
		n++;
		for(i = j; i < len s && !comsep(s[i]); i++)
			;
		while(i < len s && comsep(s[i]))
			i++;
	}
	a := array[n] of real;
	for(; l != nil; l = tl l)
		a[--n] = hd l;
	return a;
}

comsep(c: int): int
{
	return c == ',' || c == ';' || c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == 16r0c;
}

# a point of the viewport w by h of svg n, in the units of its viewBox
inview(d: ref Doc, n: int, x, y, w, h: real): (real, real)
{
	(k, l) := sys->tokenize(d.attr(n, "viewBox"), " ,\t\r\n");
	if(k < 4)
		return (x, y);
	(vx, vy, vw, vh) := (real hd l, real hd tl l, real hd tl tl l, real hd tl tl tl l);
	if(vw <= 0.0 || vh <= 0.0 || w <= 0.0 || h <= 0.0)
		return (x, y);
	(sx, sy) := (w / vw, h / vh);
	how := d.attr(n, "preserveAspectRatio");
	if(index(how, "none") < 0) {
		if(index(how, "slice") >= 0)
			sx = sy = math->fmax(sx, sy);
		else
			sx = sy = math->fmin(sx, sy);
		(ax, ay) := (0.5, 0.5);
		if(index(how, "xMin") >= 0)
			ax = 0.0;
		else if(index(how, "xMax") >= 0)
			ax = 1.0;
		if(index(how, "YMin") >= 0)
			ay = 0.0;
		else if(index(how, "YMax") >= 0)
			ay = 1.0;
		x -= (w - vw * sx) * ax;
		y -= (h - vh * sy) * ay;
	}
	return (x / sx + vx, y / sy + vy);
}

# the element drawn last at x, y (in n's units) of those in n; 0 for none
svgunder(d: ref Doc, cs: ref Style->Computed, n: int, x, y: real, depth: int): int
{
	if(depth > 32)
		return 0;
	for(k := d.nodes[n].last; k != 0; k = d.nodes[k].prev)
		if((r := svgunder1(d, cs, k, x, y, depth)) != 0)
			return r;
	return 0;
}

svghitk := 1.0;	# pixels to a unit of what is looked at

svgunder1(d: ref Doc, cs: ref Style->Computed, k: int, x, y: real, depth: int): int
{
	o := svghitk;
	r := svgunder2(d, cs, k, x, y, depth);
	svghitk = o;
	if(svgall && r > 0) {
		svghits = r :: svghits;
		r = 0;
	}
	return r;
}

svggeom := 0;	# looking in a <clipPath>: shapes alone, however they are painted

# whether what k is clipped to leaves x, y, in its units, out
svgclippedout(d: ref Doc, cs: ref Style->Computed, k: int, x, y: real, depth: int): int
{
	if(depth > 32)
		return 0;
	c := cs.st[k].clip;
	u := "";
	if(c != nil && c.kind == Style->SHurl)
		u = c.d;
	else if(c != nil) {
		if((ds := svgclip(d, cs, k)) == nil)
			return 0;
		(o, nil) := shape->pathdata(ds);
		wind := ~0;
		if(c.wind == 1)
			wind = 1;
		return o != nil && !shape->inside(o.flat(), x, y, wind);
	} else {
		v := d.attr(k, "clip-path");
		if(v == nil)
			return 0;
		t := css->tokenize(v);
		if(len t == 0 || t[0].kind != Css->Kfunction || t[0].s != "url")
			return 0;
		u = css->tostring(t[0].kids);
		if(len u > 1 && u[0] == '"')
			u = u[1:len u - 1];
	}
	if(len u < 2 || u[0] != '#' || (m := elementid(d, u[1:])) == 0 || d.nodes[m].name != "clipPath" || m >= len cs.st || cs.st[m] == nil)
		return 0;
	if(d.attr(m, "clipPathUnits") == "objectBoundingBox") {
		b := svgbbox(d, cs, k, 0);
		if(b == nil || b[2] <= b[0] || b[3] <= b[1])
			return 1;
		(x, y) = ((x - b[0]) / (b[2] - b[0]), (y - b[1]) / (b[3] - b[1]));
	}
	if((a := svgmatrix(d, cs, m)) != nil) {
		det := a[0]*a[3] - a[1]*a[2];
		if(det == 0.0)
			return 1;
		(tx, ty) := (x - a[4], y - a[5]);
		(x, y) = ((a[3]*tx - a[2]*ty) / det, (a[0]*ty - a[1]*tx) / det);
	}
	if(svgclippedout(d, cs, m, x, y, depth + 1))
		return 1;
	(all, geom) := (svgall, svggeom);
	(svgall, svggeom) = (0, 1);
	in := svgunder(d, cs, m, x, y, depth + 1);
	(svgall, svggeom) = (all, geom);
	return in == 0;
}

svgunder2(d: ref Doc, cs: ref Style->Computed, k: int, x, y: real, depth: int): int
{
	nd := d.nodes[k];
	if(nd.kind != Dom->Element || nd.ns != Dom->SVG || k >= len cs.st || (st := cs.st[k]) == nil || st.display == Style->Dnone)
		return 0;
	if((m := svgmatrix(d, cs, k)) != nil) {
		det := m[0]*m[3] - m[1]*m[2];
		if(det == 0.0)
			return 0;
		(tx, ty) := (x - m[4], y - m[5]);
		(x, y) = ((m[3]*tx - m[2]*ty) / det, (m[0]*ty - m[1]*tx) / det);
		svghitk *= math->sqrt(math->fabs(det));
	}
	if(svgclippedout(d, cs, k, x, y, depth))
		return 0;
	case nd.name {
	"g" or "a" or "switch" =>
		if((r := svgunder(d, cs, k, x, y, depth + 1)) == 0 && st.pointer == Style->PEbox && (gb := svgbbox(d, cs, k, 0)) != nil &&
		   x >= gb[0] && x <= gb[2] && y >= gb[1] && y <= gb[3])
			return k;
		return r;
	"svg" =>
		(vw, vh) := svgview;
		(w, h) := (svgnum(d, cs, k, "width", vw), svgnum(d, cs, k, "height", vh));
		if(w <= 0.0)
			w = vw;
		if(h <= 0.0)
			h = vh;
		(x, y) = (x - svgnum(d, cs, k, "x", vw), y - svgnum(d, cs, k, "y", vh));
		if(x < 0.0 || y < 0.0 || x > w || y > h)
			return 0;
		(x, y) = inview(d, k, x, y, w, h);
		oview := svgview;
		svgview = viewport(d, k, w, h);
		r := svgunder(d, cs, k, x, y, depth + 1);
		svgview = oview;
		return r;
	"use" =>
		if((t := usedby(d, k)) == 0)
			return 0;
		(x, y) = (x - svgnum(d, cs, k, "x", svgview.t0), y - svgnum(d, cs, k, "y", svgview.t1));
		all := svgall;
		svgall = 0;
		in := svgunder1(d, cs, t, x, y, depth + 1);
		svgall = all;
		if(in != 0)
			return k;	# (what it copies is in a tree of its own)
		return 0;
	"rect" or "circle" or "ellipse" or "path" or "polygon" or "polyline" or "line" or "image" or "text" or "foreignObject" =>
		;
	* =>
		return 0;
	}
	# which of its fill and its line are hit (SVG 2 §15.6)
	(fill, line) := (0, 0.0);
	visible := st.visibility == Style->Vvisible;
	pic := nd.name == "image" || nd.name == "foreignObject";
	case st.pointer {
	Style->PEnone =>	;
	Style->PEauto or Style->PEvpainted =>
		if(visible && (pic || svgpainted(d, cs, k, "fill") != "none"))
			fill = 1;
		if(visible && svgpainted(d, cs, k, "stroke") != "none")
			line = 1.0;
	Style->PEvfill =>	fill = visible;
	Style->PEvstroke =>	line = real visible;
	Style->PEvisible =>	(fill, line) = (visible, real visible);
	Style->PEpainted =>
		fill = pic || svgpainted(d, cs, k, "fill") != "none";
		line = real (svgpainted(d, cs, k, "stroke") != "none");
	Style->PEfill =>	fill = 1;
	Style->PEstroke =>	line = 1.0;
	* =>	(fill, line) = (1, 1.0);
	}
	if(svggeom)
		(fill, line) = (visible, 0.0);
	if(!fill && line == 0.0)
		return 0;
	b := svgbbox(d, cs, k, 0);
	if(b == nil)
		return 0;
	if(st.pointer == Style->PEbox && !svggeom) {
		if(x < b[0] || x > b[2] || y < b[1] || y > b[3])
			return 0;
		return k;
	}
	if(line > 0.0) {
		line = strokewide(d, cs, k) / 2.0;
		if(svghitk > 0.0 && svgprop(d, cs, k, "vector-effect") == "non-scaling-stroke")
			line /= svghitk;
	}
	if(pic)
		line = 0.0;
	if(x < b[0] - line || x > b[2] + line || y < b[1] - line || y > b[3] + line)
		return 0;
	polys: list of array of real;
	case nd.name {
	"circle" or "ellipse" =>
		o := Outline.new();
		o.ellipse((b[0] + b[2]) / 2.0, (b[1] + b[3]) / 2.0, (b[2] - b[0]) / 2.0, (b[3] - b[1]) / 2.0);
		polys = o.flat();
	"path" =>
		(o, nil) := shape->pathdata(svgprop(d, cs, k, "d"));
		polys = o.flat();
	"polygon" or "polyline" or "line" =>
		(np, l) := sys->tokenize(d.attr(k, "points"), " ,\t\r\n");
		a := array[np & ~1] of real;
		for(i := 0; i < len a; i++) {
			a[i] = real hd l;
			l = tl l;
		}
		if(nd.name == "line")
			a = array[] of {svgnum(d, cs, k, "x1", svgview.t0), svgnum(d, cs, k, "y1", svgview.t1),
				svgnum(d, cs, k, "x2", svgview.t0), svgnum(d, cs, k, "y2", svgview.t1)};
		polys = a :: nil;
	* =>
		# (text is hit anywhere in its characters' cells, by either)
		if((fill || nd.name == "text") && x >= b[0] && x <= b[2] && y >= b[1] && y <= b[3])
			return k;
		if(line == 0.0 || x > b[0] + line && x < b[2] - line && y > b[1] + line && y < b[3] - line)
			return 0;
		return k;
	}
	wind := ~0;
	rule := "fill-rule";
	if(svggeom)
		rule = "clip-rule";
	if(svgprop(d, cs, k, rule) == "evenodd")
		wind = 1;
	if(nd.name != "line" && fill && shape->inside(polys, x, y, wind))
		return k;
	if(line > 0.0)
		for(; polys != nil; polys = tl polys) {
			q := hd polys;
			for(i := 0; i + 3 < len q; i += 2)
				if(fromline(x, y, q[i], q[i+1], q[i+2], q[i+3]) <= line + 0.01)
					return k;
		}
	return 0;
}

# how far x, y is from the line x0, y0 to x1, y1
fromline(x, y, x0, y0, x1, y1: real): real
{
	(dx, dy) := (x1 - x0, y1 - y0);
	t := 0.0;
	if((l := dx*dx + dy*dy) > 0.0)
		t = math->fmax(0.0, math->fmin(1.0, ((x - x0)*dx + (y - y0)*dy) / l));
	return math->hypot(x - x0 - t*dx, y - y0 - t*dy);
}

# the element of its own document <use> n draws; 0 for none
usedby(d: ref Doc, n: int): int
{
	h := d.attr(n, "href");
	if(h == nil)
		h = d.attr(n, "xlink:href");
	if(len h < 2 || h[0] != '#')
		return 0;
	return elementid(d, h[1:]);
}

viewport(d: ref Doc, n: int, w, h: real): (real, real)
{
	if((v := d.attr(n, "viewBox")) != nil) {
		(k, l) := sys->tokenize(v, " ,\t\r\n");
		if(k >= 4)
			return (real hd tl tl l, real hd tl tl tl l);
	}
	ow := d.attr(n, "width");
	oh := d.attr(n, "height");
	if(ow != nil && oh != nil && !pctattr(ow) && !pctattr(oh))
		return (real num(ow), real num(oh));
	return (w, h);
}

# What a style sheet, or its attributes, transform an element in an svg
# by, as SVG's matrix (Transforms 1 §8); nil for nothing.
# whether the path st moves along is in contents that are skipped
# (content-visibility-svg-forced-layout)
motionhidden(d: ref Doc, cs: ref Style->Computed, st: ref Style->St): int
{
	sh := st.motion.path;
	if(sh == nil || sh.kind != Style->SHurl || len sh.d < 2 || sh.d[0] != '#')
		return 0;
	for(p := elementid(d, sh.d[1:]); p != 0; p = d.nodes[p].parent)
		if(p < len cs.st && cs.st[p] != nil && cs.st[p].cvis == 2)
			return 1;
	return 0;
}

svgmatrix(d: ref Doc, cs: ref Style->Computed, n: int): array of real
{
	st := cs.st[n];
	if(st == nil || !st.translated)
		return nil;
	tfs := st.tfs;
	if(tfs == nil)
		tfs = array[] of {ref Style->Tf(Style->TFtranslate, nil, st.tx, st.ty, nil, nil)};
	(w, h) := svgview;
	(x, y) := (0.0, 0.0);
	if(st.tbox != Style->SBnone) {
		osb := strokedbb;
		strokedbb = st.tbox == Style->SBborder || st.tbox == Style->SBstroke;
		b := svgbbox(d, cs, n, 0);
		strokedbb = osb;
		if(b != nil) {
			(x, y, w, h) = (b[0], b[1], b[2] - b[0], b[3] - b[1]);
		} else
			(w, h) = (0.0, 0.0);
	}
	z := zdpr(st);	# a style's lengths are in device pixels
	(w, h) = (w*z, h*z);
	(ox, oy) := (x*z + st.tox.resolve(w), y*z + st.toy.resolve(h));
	if(st.motion != nil && !motionhidden(d, cs, st))
		tfs = layout->svgmoved(d, st, tfs, x*z, y*z, w, h, ox, oy);
	m := shape->transform(tfs, w, h, ox, oy, st.toz);
	return array[] of {m[0], m[1], m[4], m[5], m[12]/z, m[13]/z};
}

# a basic shape an element in an svg is clipped to, as path data in its
# own units (Masking 1 §3.5: the CSS boxes that SVG has not are the
# stroke's, or the fill's); nil if what it is of is not known
svgclip(d: ref Doc, cs: ref Style->Computed, n: int): string
{
	c := cs.st[n].clip;
	b := svgbbox(d, cs, n, 0);
	case c.box {
	Style->SBview =>
		(w, h) := svgview;
		b = array[] of {0.0, 0.0, w, h};
	Style->SBfill or Style->SBcontent or Style->SBpadding =>
		;
	* =>
		osb := strokedbb;
		strokedbb = 1;
		b = svgbbox(d, cs, n, 0);
		strokedbb = osb;
	}
	if(b == nil)
		return nil;
	z := zdpr(cs.st[n]);
	(w, h) := (b[2] - b[0], b[3] - b[1]);
	o: ref Shape->Outline;
	if(c.kind == Style->SHbox) {
		o = Outline.new();
		o.rrect(0.0, 0.0, w*z, h*z, array[8] of {* => 0.0});
	} else
		o = shape->outline(c, w*z, h*z);
	if(o == nil)
		return nil;
	o = o.map(array[] of {1.0/z, 0.0, 0.0, 1.0/z, b[0], b[1]});
	s := "";
	k := 0;
	for(i := 0; i < o.n; i++) {
		np := 1;
		case int o.op[i] {
		'm' =>	s += "M";
		'l' =>	s += "L";
		'c' =>	s += "C"; np = 3;
		'z' =>	s += "Z"; np = 0;
		}
		for(np *= 2; np > 0; np--)
			s += sys->sprint(" %g", o.v[k++]);
	}
	return s;
}

# an element's clip-path or mask, as it or its style attribute says
clipping(d: ref Doc, n: int): string
{
	if((v := d.attr(n, "clip-path")) != nil || (v = d.attr(n, "mask")) != nil)
		return v;
	if((v = d.attr(n, "style")) != nil && (index(v, "clip-path") >= 0 || index(v, "mask") >= 0))
		return v;
	return nil;
}

# the width of an element's stroke, 0 for none
# what n is painted with, its fill or its stroke: an attribute is the
# element's where no sheet gives it one
svgpainted(d: ref Doc, cs: ref Style->Computed, n: int, name: string): string
{
	for(; n > 0 && d.nodes[n].ns == Dom->SVG; n = d.nodes[n].parent) {
		(v, up) := (stpaint(cs, n, name), stpaint(cs, d.nodes[n].parent, name));
		a := d.attr(n, name);
		if(v != up && v != nil)
			return v;
		if(a != nil && a != "inherit")
			return a;
	}
	if(name == "fill")
		return "black";
	return "none";
}

stpaint(cs: ref Style->Computed, n: int, name: string): string
{
	if(n <= 0 || n >= len cs.st || cs.st[n] == nil)
		return nil;
	if(name == "fill")
		return cs.st[n].svgfill;
	return cs.st[n].svgstroke;
}

strokewide(d: ref Doc, cs: ref Style->Computed, n: int): real
{
	for(; n > 0 && d.nodes[n].ns == Dom->SVG; n = d.nodes[n].parent)
		if((v := svgprop(d, cs, n, "stroke-width")) != nil)
			return real v;
	return 1.0;
}

strokeof(d: ref Doc, cs: ref Style->Computed, n: int): real
{
	w := "";
	on := 0;
	for(; n > 0 && d.nodes[n].ns == Dom->SVG; n = d.nodes[n].parent) {
		if((v := svgprop(d, cs, n, "stroke-width")) != nil && w == "")
			w = v;
		if(!on) {
			v = d.attr(n, "stroke");
			if(cs.st[n] != nil && cs.st[n].svgstroke != nil)
				v = cs.st[n].svgstroke;
			if(v == "none")
				return 0.0;
			on = v != nil;
		}
	}
	if(!on)
		return 0.0;
	if(w == "")
		return 1.0;
	return real w;
}

# a property's value from a style sheet, else its attribute's
svgprop(d: ref Doc, cs: ref Style->Computed, n: int, name: string): string
{
	if(n < len cs.st && cs.st[n] != nil)
		for(l := cs.st[n].svgp; l != nil; l = tl l)
			if((hd l).t0 == name)
				return (hd l).t1;
	return d.attr(n, name);
}

# geometry property nm's value where it is a percentage and a length
# together, as style.b leaves it ("calc(50% 50)"): in the viewport of
# what is being written
# an attribute's calc() (or another function of lengths), as style.b
# leaves a property's
calcattr(d: ref Doc, cs: ref Style->Computed, n: int, v: string): string
{
	if(index(v, "(") <= 0 || prefix(v, "calc(") && index(v, "% ") > 0 && index(v[5:], "(") < 0 && index(v, "+") < 0 && index(v, "- ") < 0 ||
	   cs == nil || n >= len cs.st || cs.st[n] == nil)
		return v;
	(ok, l, pct) := svgcalc(v, d, cs, n);
	if(!ok)
		return v;
	if(pct == 0.0)
		return sys->sprint("%g", l);
	return sys->sprint("calc(%g%% %g)", pct, l);
}

geomcalc(nm, v: string): string
{
	if(len v < 5 || v[0:5] != "calc(")
		return v;
	for(i := 5; i < len v && v[i] != '%'; i++)
		;
	if(i >= len v)
		return v;
	(w, h) := svgview;
	b := w;
	case nm {
	"cy" or "y" or "ry" or "y1" or "y2" or "height" =>	b = h;
	"r" or "stroke-width" or "stroke-dashoffset" =>	b = math->sqrt((w*w + h*h) / 2.0);
	}
	return sys->sprint("%g", real v[5:i] * b / 100.0 + real v[i+1:len v - 1]);
}

nonneg(v: real): real
{
	if(v < 0.0)
		return 0.0;
	return v;
}

svgnum(d: ref Doc, cs: ref Style->Computed, n: int, name: string, basis: real): real
{
	v := svgprop(d, cs, n, name);
	if(v == nil)
		return 0.0;
	v = geomcalc(name, calcattr(d, cs, n, v));
	if(pctattr(v))
		return real v * basis / 100.0;
	if(relunit(v) && n < len cs.st && cs.st[n] != nil) {
		(ok, l) := svglength(v, d, cs, n);
		if(ok)
			return l;
	}
	k := len v;
	while(k > 0 && (v[k-1] >= 'a' && v[k-1] <= 'z' || v[k-1] >= 'A' && v[k-1] <= 'Z'))
		k--;
	r := real v;
	case lower(v[k:]) {
	"pt" =>	r *= 4.0/3.0;
	"pc" =>	r *= 16.0;
	"in" =>	r *= 96.0;
	"cm" =>	r *= 96.0/2.54;
	"mm" =>	r *= 96.0/25.4;
	"q" =>	r *= 96.0/101.6;
	}
	return r;
}

# An element's bounding box, x0 y0 x1 y1, in its own units before its
# own transform (what holds others: around them as they are
# transformed); nil for one that has none.  Text's is not known here.
strokedbb: int;	# svgbbox takes each shape's stroke in (transform-box: stroke-box)

svgbbox(d: ref Doc, cs: ref Style->Computed, n, depth: int): array of real
{
	b := svgbbox1(d, cs, n, depth);
	if(!strokedbb || b == nil)
		return b;
	case d.nodes[n].name {
	"g" or "svg" or "a" or "switch" or "use" =>
		return b;
	}
	if(svgprop(d, cs, n, "vector-effect") == "non-scaling-stroke")
		return b;	# (as Blink has it: svgbox-stroke-box-003)
	e := strokeof(d, cs, n) / 2.0;
	return array[] of {b[0] - e, b[1] - e, b[2] + e, b[3] + e};
}

svgbbox1(d: ref Doc, cs: ref Style->Computed, n, depth: int): array of real
{
	nd := d.nodes[n];
	if(nd.kind != Dom->Element || depth > 32)
		return nil;
	st: ref Style->St;
	if(n < len cs.st)
		st = cs.st[n];
	if(st != nil && st.display == Style->Dnone)
		return nil;
	(vw, vh) := svgview;
	vd := math->sqrt((vw*vw + vh*vh)/2.0);
	x := svgnum(d, cs, n, "x", vw);
	y := svgnum(d, cs, n, "y", vh);
	case nd.name {
	"rect" or "image" or "foreignObject" =>
		w := svgnum(d, cs, n, "width", vw);
		h := svgnum(d, cs, n, "height", vh);
		if(st != nil && st.width.kind == Style->Lpx)
			w = st.width.resolve(vw);
		if(st != nil && st.height.kind == Style->Lpx)
			h = st.height.resolve(vh);
		if(nd.name == "image")
			(w, h) = svgimgsize(d, cs, n, w, h);
		if((w <= 0.0 || h <= 0.0) && (nd.name != "image" || d.attr(n, "width") != nil && d.attr(n, "height") != nil))
			return nil;	# not drawn (SVG 2 §9.2)
		return array[] of {x, y, x + w, y + h};
	"circle" or "ellipse" =>
		cx := svgnum(d, cs, n, "cx", vw);
		cy := svgnum(d, cs, n, "cy", vh);
		rx := svgnum(d, cs, n, "rx", vw);
		ry := svgnum(d, cs, n, "ry", vh);
		(ax, ay) := (svgprop(d, cs, n, "rx"), svgprop(d, cs, n, "ry"));
		if(nd.name == "circle")
			rx = ry = svgnum(d, cs, n, "r", vd);
		else if(ax == nil || ax == "auto" || rx < 0.0)
			rx = ry;
		else if(ay == nil || ay == "auto" || ry < 0.0)
			ry = rx;
		if(rx <= 0.0 || ry <= 0.0)
			return nil;
		return array[] of {cx - rx, cy - ry, cx + rx, cy + ry};
	"line" =>
		(x0, y0) := (svgnum(d, cs, n, "x1", vw), svgnum(d, cs, n, "y1", vh));
		(x1, y1) := (svgnum(d, cs, n, "x2", vw), svgnum(d, cs, n, "y2", vh));
		return array[] of {math->fmin(x0, x1), math->fmin(y0, y1), math->fmax(x0, x1), math->fmax(y0, y1)};
	"polygon" or "polyline" =>
		(nil, l) := sys->tokenize(d.attr(n, "points"), " ,\t\r\n");
		b: array of real;
		if(l == nil || (c := d.attr(n, "points")[0]) == ',' || c != ' ' && c != '\t' && c != '\r' && c != '\n' && !(c >= '0' && c <= '9' || c == '-' || c == '+' || c == '.'))
			return nil;
		for(; l != nil && tl l != nil; l = tl tl l)
			b = around(b, real hd l, real hd tl l);
		return b;
	"path" =>
		(o, nil) := shape->pathdata(svgprop(d, cs, n, "d"));
		b: array of real;
		for(l := o.flat(); l != nil; l = tl l)
			for(i := 0; i < len hd l; i += 2)
				b = around(b, (hd l)[i], (hd l)[i+1]);
		return b;
	"text" =>
		(nil, b) := settext(d, cs, n, 0);
		return b;
	"g" or "svg" or "a" or "switch" =>
		b: array of real;
		for(c := nd.first; c != 0; c = d.nodes[c].next)
			b = aroundkid(d, cs, c, depth, b);
		return b;
	"use" =>
		h := d.attr(n, "href");
		if(h == nil)
			h = d.attr(n, "xlink:href");
		if(h == nil || h[0] != '#' || (t := elementid(d, h[1:])) == 0)
			return nil;
		b := aroundkid(d, cs, t, depth, nil);
		if(b == nil)
			return nil;
		return array[] of {b[0] + x, b[1] + y, b[2] + x, b[3] + y};
	}
	return nil;
}

aroundkid(d: ref Doc, cs: ref Style->Computed, c, depth: int, b: array of real): array of real
{
	k := svgbbox(d, cs, c, depth + 1);
	if(k == nil)
		return b;
	m: array of real;
	if(c < len cs.st)
		m = svgmatrix(d, cs, c);
	for(i := 0; i < 4; i++) {
		(x, y) := (k[(i & 1) * 2], k[(i >> 1) * 2 + 1]);
		if(m != nil)
			(x, y) = (m[0]*x + m[2]*y + m[4], m[1]*x + m[3]*y + m[5]);
		b = around(b, x, y);
	}
	return b;
}

around(b: array of real, x, y: real): array of real
{
	if(b == nil)
		return array[] of {x, y, x, y};
	b[0] = math->fmin(b[0], x);
	b[1] = math->fmin(b[1], y);
	b[2] = math->fmax(b[2], x);
	b[3] = math->fmax(b[3], y);
	return b;
}

pctof(v: string): real
{
	if(v == nil)
		return 1.0;
	return real v / 100.0;
}

pctattr(v: string): int
{
	for(i := len v - 1; i >= 0 && (v[i] == ' ' || v[i] == '\t'); i--)
		;
	return i >= 0 && v[i] == '%';
}

# What an inline svg refers to (a <use href="#icon-news">, a
# fill="url(#g)") and does not hold, from elsewhere in the document: a
# page's icons are uses of symbols in one sprite <svg> (NPR's 281), and
# each svg is drawn as a document of its own.  Copied as written, so a
# symbol's currentColor is the use's.  Its own references followed a
# few deep.
svgdefs(d: ref Doc, cs: ref Style->Computed, body: string): string
{
	(have, want) := svgids(body);
	if(want == nil)
		return "";
	defs := "";
	for(round := 0; want != nil && round < 4; round++) {
		more := "";
		for(; want != nil; want = tl want) {
			id := hd want;
			if(member(id, have))
				continue;
			have = id :: have;
			if((m := elementid(d, id)) != 0 && d.nodes[m].ns == Dom->SVG && skipped(d, cs, m)) {
				if(d.nodes[m].name == "mask")
					more += "<mask id=\"" + xmlesc(id) + "\"></mask>";	# (nothing of what it masks)
			} else if(m != 0 && d.nodes[m].ns == Dom->SVG)
				more += xmlnode(d, cs, m, ofclip(d, cs, m));
		}
		defs += more;
		(nil, want) = svgids(more);
	}
	if(defs == "")
		return "";
	return "<defs data-own=\"1\">" + defs + "</defs>";
}

# whether n is in what content-visibility: hidden skips: no resource
# of anything's then (content-visibility-svg-gradient)
skipped(d: ref Doc, cs: ref Style->Computed, n: int): int
{
	if(cs == nil)
		return 0;
	fl := dom->flat(d);
	for(k := 0; n != 0 && k < 1000; k++) {
		if(n < len cs.st && cs.st[n] != nil && cs.st[n].cvis == 2)
			return 1;
		if(fl != nil && n < len fl.parent)
			n = fl.parent[n];
		else
			n = d.nodes[n].parent;
	}
	return 0;
}

# a clip path is written with its style, over its parent's: it is not
# drawn where it is named, with what that passes down, as a symbol is
# (clip-path-transform-mutated-001)
ofclip(d: ref Doc, cs: ref Style->Computed, n: int): ref Style->St
{
	p := d.nodes[n].parent;
	if(d.nodes[n].name != "clipPath" && d.nodes[n].name != "pattern" || cs == nil || n >= len cs.st || cs.st[n] == nil || p >= len cs.st)
		return nil;
	return cs.st[p];
}

# the attribute that is an element's transform property
tname(name: string): string
{
	case name {
	"linearGradient" or "radialGradient" =>	return "gradientTransform";
	"pattern" =>	return "patternTransform";
	}
	return "transform";
}

# the paint servers and markers of other documents that v names
# (url(x.svg#a)), under the ids they have here, and those documents'
# content
extpaint(d: ref Doc, v: string): (string, string)
{
	def := "";
	if(curpg == nil || curpg.doc != d)
		return (v, def);
	for((i, e, u) := nexturl(v, 0); i >= 0; (i, e, u) = nexturl(v, e)) {
		if(u == "" || u[0] == '#')
			continue;
		u = paintdoc(d, u);
		names := array[] of {"linearGradient", "radialGradient", "pattern", "marker"};
		for(k := 0; k < len names; k++) {
			(id, x) := extmask(curpg, u, names[k]);
			if(id == nil)
				continue;
			id = "url(#" + id + ")";
			v = v[0:i] + id + v[e:];
			e = i + len id;
			def += x;
			break;
		}
	}
	return (v, def);
}

# the next url() in v from at: where it is, and what it holds
nexturl(v: string, at: int): (int, int, string)
{
	i := index(v[at:], "url(");
	if(i < 0)
		return (-1, 0, nil);
	i += at;
	k := i + 4;
	while(k < len v && (v[k] == ' ' || v[k] == '\n' || v[k] == '\t'))
		k++;
	if(k < len v && (v[k] == '"' || v[k] == '\'')) {
		for(e := k + 1; e < len v && v[e] != v[k]; e++)
			;
		u := trim(v[k+1:e]);
		while(e < len v && v[e] != ')')
			e++;
		if(e < len v)
			e++;
		return (i, e, u);
	}
	for(e := k; e < len v && v[e] != ')'; e++)
		;
	u := trim(v[k:e]);
	if(e < len v)
		e++;
	return (i, e, u);
}

# the documents an element's fill, stroke and markers are in
paintdocs(d: ref Doc, st: ref Style->St, n: int): list of string
{
	urls: list of string;
	vals: list of string;
	if(st != nil)
		vals = st.svgfill :: st.svgstroke :: nil;
	for(a := d.nodes[n].attrs; a != nil; a = tl a)
		case (hd a).t0 {
		"fill" or "stroke" or "marker-start" or "marker-mid" or "marker-end" or "style" =>
			vals = (hd a).t1 :: vals;
		}
	for(; vals != nil; vals = tl vals)
		for((i, e, u) := nexturl(hd vals, 0); i >= 0; (i, e, u) = nexturl(hd vals, e))
			if(u != "" && u[0] != '#' && index(u, "#") > 0)
				urls = cutfragment(paintdoc(d, u)).t0 :: urls;
	return urls;
}

# the document u names as it is asked for: another origin's only if it
# lets this one have it (SVG 2 16.1.5; url-processing-fetch-properties)
paintdoc(d: ref Doc, u: string): string
{
	u = d.encquery(style->resolveurl(d.url, u));
	if(!prefix(u, "http:") && !prefix(u, "https:") || urlorigin(u) == urlorigin(d.url))
		return u;
	return u + "\u0001cors=anonymous\u0001base=" + d.url;
}

# the ids an svg's markup defines and those it names (href="#x",
# xlink:href="#x", url(#x))
svgids(s: string): (list of string, list of string)
{
	have, want: list of string;
	for(i := 0; i < len s; i++) {
		if(s[i] == ' ' && i + 5 < len s && s[i+1:i+5] == "id=\"") {
			e := i + 5;
			while(e < len s && s[e] != '"')
				e++;
			have = s[i+5:e] :: have;
		} else if(s[i] == 'h' && i + 7 < len s && s[i:i+7] == "href=\"#") {
			e := i + 7;
			while(e < len s && s[e] != '"')
				e++;
			if(e > i + 7)
				want = s[i+7:e] :: want;
		} else if(s[i] == 'u' && i + 5 < len s && s[i:i+5] == "url(#") {
			e := i + 5;
			while(e < len s && s[e] != ')' && s[e] != '"' && s[e] != '\'' && s[e] != ' ')
				e++;
			if(e > i + 5)
				want = s[i+5:e] :: want;
		}
	}
	return (have, want);
}

# the element with id, 0 for none: the document's ids indexed once a
# generation
Nids: con 512;
iddoc: ref Doc;
idgen := -1;
idtab: array of list of (string, int);

# n was in the document, or never was: at the top of what it is in, an
# element (a shadow tree's or a template's top is none)
removed(d: ref Doc, n: int): int
{
	while(d.nodes[n].parent != 0) {
		n = d.nodes[n].parent;
		if(d.nodes[n].name == "template" && d.nodes[n].ns == Dom->HTML)
			return 1;	# (in a template's contents)
	}
	return n != 1 && d.nodes[n].kind == Dom->Element;
}

elementid(d: ref Doc, id: string): int
{
	if(d != iddoc || d.gen != idgen || idtab == nil) {
		idtab = array[Nids] of list of (string, int);
		for(i := len d.nodes - 1; i > 0; i--) {
			nd := d.nodes[i];
			if(nd == nil || nd.kind != Dom->Element)
				continue;
			for(a := nd.attrs; a != nil; a = tl a)
				if((hd a).t0 == "id") {
					v := (hd a).t1;
					k := idhash(v);
					idtab[k] = (v, i) :: idtab[k];	# the first in the document last pushed: first found
					break;
				}
		}
		iddoc = d;
		idgen = d.gen;
	}
	for(l := idtab[idhash(id)]; l != nil; l = tl l)
		if((hd l).t0 == id && !removed(d, (hd l).t1))
			return (hd l).t1;
	return 0;
}

idhash(s: string): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h * 31 + s[i]) & 16r7fffffff;
	return h % Nids;
}

num(s: string): string
{
	i := 0;
	while(i < len s && (s[i] >= '0' && s[i] <= '9' || s[i] == '.'))
		i++;
	return s[0:i];
}

# An element inside an inline svg, with what the page's style sheets
# give it that its parent does not have (.logo__text { fill: ... }) as
# a style that its own style attribute follows.
xmlnode(d: ref Doc, cs: ref Style->Computed, n: int, pst: ref Style->St): string
{
	nd := d.nodes[n];
	case nd.kind {
	Dom->Text =>
		for(rl := svgruns; rl != nil; rl = tl rl)
			if((hd rl).t0 == n)
				return (hd rl).t1;
		return xmlesc(nd.text);
	Dom->Element =>
		st: ref Style->St;
		if(cs != nil && n < len cs.st)
			st = cs.st[n];
		if(st != nil && pst != nil && st.display == Style->Dnone && nd.name != "style")
			return "";	# not drawn (is-default-ns-003); its sheet is the drawing's
		if(nd.name == "filter")
			return filternode(d, cs, n);
		masktype := "";
		if(nd.name == "mask" && st != nil)
			masktype = svgprop(d, cs, n, "mask-type");
		css := "";
		mx: array of real;	# its transform
		if(st != nil && pst != nil) {
			if(st.color != pst.color)
				css += sys->sprint(";color:#%.6x", (st.color >> 8) & 16rFFFFFF);
			if(st.svgfill != nil && st.svgfill != pst.svgfill)
				css += ";fill:" + st.svgfill;
			if(st.svgstroke != nil && st.svgstroke != pst.svgstroke)
				css += ";stroke:" + st.svgstroke;
			for(pl := st.svgp; pl != nil; pl = tl pl)
				if((hd pl).t0 == "d")
					;	# (an attribute, below)
				else if((hd pl).t1 == "non-scaling-stroke")
					css += sys->sprint(";vector-effect:non-scaling-stroke %g", zdpr(st));
				else
					css += ";" + (hd pl).t0 + ":" + (hd pl).t1;
			mx = svgmatrix(d, cs, n);
		}
		if(st != nil && pst != nil && st.display == Style->Dcontents) {
			# (CSS Display 3 �2.8, display-contents-svg-elements): an svg,
			# g or tspan is its contents, what it passes down kept
			# (display-contents-svg-tspan-text-fill); a use what it uses
			# with nothing of its own style; anything else is not drawn
			case nd.name {
			"svg" or "g" or "tspan" or "a" or "switch" or "textPath" =>
				w := "g";
				if(nd.name == "tspan" || nd.name == "textPath")
					w = "tspan";
				c := "<" + w;
				if(css != nil)
					c += " style=\"" + xmlesc(css[1:]) + "\"";
				c += ">";
				for(k := nd.first; k != 0; k = d.nodes[k].next)
					c += xmlnode(d, cs, k, st);
				return c + "</" + w + ">";
			"use" =>
				u := "<use";
				for(a := nd.attrs; a != nil; a = tl a)
					if((hd a).t0 != "style" && (hd a).t0 != nil && (hd a).t0[0] != 0)
						u += " " + (hd a).t0 + "=\"" + xmlesc((hd a).t1) + "\"";
				return u + "/>";
			}
			return "";
		}
		if(st != nil && pst != nil && st.opacity < 1.0)
			css += sys->sprint(";opacity:%g", st.opacity);
		s := "<" + nd.name;
		if(nd.name == "text")
			s = "<g data-text=\"1\"";	# (its characters are paths: settext)
		fo := "";
		uses := "";	# what it draws from other documents
		paints := "";
		if(nd.name == "foreignObject") {
			if(st == nil || (fo = foreignpic(d, cs, n)) == "")
				if(st == nil || st.filter == nil)
					return "";
			s = "<image" + fo;
			if(fo == "")
				s = "<g";	# (nothing in it, which a filter may flood)
		}
		# width and height a stylesheet gives a rect, image or
		# foreignObject (SVG 2's geometry properties) over its
		# attributes (rounded-overflow-clip-visible)
		# (not an svg inside another, whose are its attributes' alone:
		# svg/styling/nested-svg-sizing)
		(gw, gh) := ("", "");
		if(st != nil && pst != nil && !(nd.name == "svg" && nd.parent != 0 && d.nodes[nd.parent].ns == Dom->SVG))
		case nd.name {
		"rect" or "image" or "svg" =>
			if(st.width.kind == Style->Lpx || st.width.kind == Style->Lcalc)
				gw = sys->sprint("%g", nonneg(st.width.resolve(svgview.t0 * zdpr(st)) / zdpr(st)));
			if(st.height.kind == Style->Lpx || st.height.kind == Style->Lcalc)
				gh = sys->sprint("%g", nonneg(st.height.resolve(svgview.t1 * zdpr(st)) / zdpr(st)));
			if(nd.name == "image" && (gw == "" || gh == "") && curpg != nil && curpg.doc == d &&
			   (d.attr(n, "width") != nil && cssauto(n, "width") || d.attr(n, "height") != nil && cssauto(n, "height"))) {
				(aw, ah) := svgimgsize(d, cs, n, svgnum(d, cs, n, "width", svgview.t0), svgnum(d, cs, n, "height", svgview.t1));
				(gw, gh) = (sys->sprint("%g", aw), sys->sprint("%g", ah));
			}
		}
		if(nd.name == "svg" && !extview && nd.parent != 0 && d.nodes[nd.parent].ns == Dom->SVG) {
			# one inside another, of the viewport it is in as it is here,
			# not as the drawing may be widened (svgext); an image's own
			# root keeps what it says, or it is drawn at its viewBox's size
			# whatever the image's is
			# (its style's size only when it is of the page's viewport, as
			# Chromium has it: nested-svg-sizing-viewport-units-with-ICB)
			if(st != nil && pst != nil && ofviewport(d.attr(n, "style"), "width") && st.width.kind == Style->Lpx)
				gw = sys->sprint("%g", nonneg(st.width.px / zdpr(st)));
			if(st != nil && pst != nil && ofviewport(d.attr(n, "style"), "height") && st.height.kind == Style->Lpx)
				gh = sys->sprint("%g", nonneg(st.height.px / zdpr(st)));
			if(gw == nil && ((gv := d.attr(n, "width")) == nil || pctattr(gv)))
				gw = sys->sprint("%g", pctof(gv) * svgview.t0);
			if(gh == nil && ((gv = d.attr(n, "height")) == nil || pctattr(gv)))
				gh = sys->sprint("%g", pctof(gv) * svgview.t1);
			# (what uses it may be in another viewport)
			(dw, dh) := (d.attr(n, "width"), d.attr(n, "height"));
			if(dw == nil || pctattr(dw))
				s += " data-w=\"" + givenpct(dw) + "\"";
			if(dh == nil || pctattr(dh))
				s += " data-h=\"" + givenpct(dh) + "\"";
		}
		if(gw != nil)
			s += " width=\"" + gw + "\"";
		if(gh != nil)
			s += " height=\"" + gh + "\"";
		if((nd.name == "use" || clipping(d, n) != nil || d.attr(n, "filter") != nil || st != nil && (st.filter != nil || pst != nil && (st.clip != nil || st.mask != nil))) && cs != nil && (bb := svgbbox(d, cs, n, 0)) != nil)
			s += sys->sprint(" data-bbox=\"%g %g %g %g\"", bb[0], bb[1], bb[2], bb[3]);	# what the units of its clip path and mask are of
		if(mx != nil)
			s += sys->sprint(" %s=\"matrix(%g %g %g %g %g %g)\"", tname(nd.name), mx[0], mx[1], mx[2], mx[3], mx[4], mx[5]);
		if(st != nil && pst != nil)
			for(gl := st.svgp; gl != nil; gl = tl gl)
				case (hd gl).t0 {
				"d" =>
					if(nd.name == "path")
						s += " d=\"" + xmlesc((hd gl).t1) + "\"";
				"cx" or "cy" or "r" or "rx" or "ry" or "x" or "y" =>
					if(fo == nil)
					s += " " + (hd gl).t0 + "=\"" + geomcalc((hd gl).t0, (hd gl).t1) + "\"";	# geometry: a style sheet's over the attribute
				}
		for(a := nd.attrs; a != nil; a = tl a) {
			if((hd a).t0 == nil || (hd a).t0[0] == 0)
				continue;	# (the browser's own, no XML name)
			if((hd a).t0 == "style" && css != nil) {
				css += ";" + (hd a).t1;
				continue;
			}
			if(fo != nil)
				case (hd a).t0 {
				"x" or "y" or "width" or "height" or "href" or "xlink:href" or "preserveAspectRatio" =>
					continue;
				}
			if((hd a).t0 == "width" && gw != nil || (hd a).t0 == "height" && gh != nil)
				continue;
			if(st != nil && pst != nil) {
				if((hd a).t0 == "transform" || (hd a).t0 == "transform-origin")
					continue;	# in mx, if it is one
				if(mx != nil && (hd a).t0 == tname(nd.name))
					continue;
				if((hd a).t0 == "filter" && st.filter != nil)
					continue;
				for(gl := st.svgp; gl != nil; gl = tl gl)
					if((hd gl).t0 == (hd a).t0)
						break;
				if(gl != nil)
					continue;
			}
			if(nd.name == "image" && curpg != nil && curpg.doc == d && ((hd a).t0 == "href" || (hd a).t0 == "xlink:href") && !prefix((hd a).t1, "data:")) {
				s += " " + (hd a).t0 + "=\"" + hrefdata(d, n, st != nil && st.imgorient == 1) + "\"";
				continue;
			}
			if(nd.name == "image" && ((hd a).t0 == "href" || (hd a).t0 == "xlink:href") && (vd := viewdata((hd a).t1)) != nil) {
				s += " " + (hd a).t0 + "=\"" + vd + "\"";
				continue;
			}
			if(nd.name == "use" && ((hd a).t0 == "href" || (hd a).t0 == "xlink:href") && curpg != nil && curpg.exts != nil) {
				(xi, xm) := extof(curpg, usehref(d, n));
				if(xi != "") {
					s += " href=\"#" + xi + "\"";
					uses += "<defs data-own=\"1\">" + xm + "</defs>";
					continue;
				}
			}
			if(nd.name == "use" && ((hd a).t0 == "href" || (hd a).t0 == "xlink:href") && st != nil && (im := instancemarkup(d, cs, n, (hd a).t1, st)) != "") {
				s += " href=\"#_use" + string n + "\"";
				uses += "<defs data-own=\"1\">" + im + "</defs>";
				continue;
			}
			av := plainurl(attrvars((hd a).t1, st));
			case (hd a).t0 {
			"fill" or "stroke" or "marker-start" or "marker-mid" or "marker-end" =>
				pd: string;
				(av, pd) = extpaint(d, av);
				paints += pd;
			}
			if(((hd a).t0 == "fill" || (hd a).t0 == "stroke") && st != nil)
				av = funccolour(av, st.color);
			if((hd a).t0 == "vector-effect" && st != nil && av == "non-scaling-stroke")
				av += sys->sprint(" %g", zdpr(st));	# (what it is not scaled by is not the zoom)
			if(st != nil && (relunit(av) || index((hd a).t1, "(") > 0)) {
				case (hd a).t0 {
				"x" or "y" or "x1" or "y1" or "x2" or "y2" or "cx" or "cy" or "r" or "rx" or "ry" or "width" or "height" or
				"stroke-width" or "stroke-dashoffset" or "fx" or "fy" =>
					if(index((hd a).t1, "var(") >= 0 && unitless(av) && d.quirks != 1 && (nd.name == "rect" || (hd a).t0 != "width" && (hd a).t0 != "height"))
						continue;	# (a property's value with var() in it is CSS's, whose lengths have units)
					av = geomcalc((hd a).t0, calcattr(d, cs, n, av));
					(ok, l) := svglength(av, d, cs, n);
					if(ok)
						av = sys->sprint("%g", l);
				}
			}
			s += " " + (hd a).t0 + "=\"" + xmlesc(av) + "\"";
		}
		def := uses + paints;
		if(st != nil && pst != nil && st.clip != nil)
			if(st.clip.kind == Style->SHurl) {
				cu := st.clip.d;
				if(cu != nil && cu[0] != '#') {
					(xi, xd) := extmask(curpg, cu, "clipPath");
					cu = "#" + xi;
					def += xd;
				}
				css += ";clip-path:url(" + cu + ")";
			} else if((cd := svgclip(d, cs, n)) != nil) {
				id := "_clip" + string n;
				css += ";clip-path:url(#" + id + ")";
				rule := "";
				if(st.clip.wind == 1)
					rule = " clip-rule=\"evenodd\"";
				def = "<clipPath id=\"" + id + "\"><path" + rule + " d=\"" + cd + "\"/></clipPath>";
			}
		if(st != nil && pst != nil && hasimage(st.mask)) {
			(mu, md) := nodemask(d, cs, n, st);
			def += md;
			css += ";mask:" + mu;
			if(len st.mask == 1 && layout->bgurl(st.mask[0].img) != nil)
				s += maskmode(st.mask[0].mode);
		}
		if(nd.name == "foreignObject")
			css += ";visibility:visible";	# (what of it shows is in its picture)
		else if(st != nil && pst != nil && (st.visibility == Style->Vvisible) != (pst.visibility == Style->Vvisible))
			if(st.visibility == Style->Vvisible)
				css += ";visibility:visible";
			else
				css += ";visibility:hidden";
		if(st != nil && pst != nil && st.filter != nil) {
			css += ";filter:" + filtertext(st.filter, st);
			def += otherfilters(st.filter);
			for(fi := 0; fi < len st.filter; fi++)
				if(st.filter[fi].op == Style->Fshadow && st.filter[fi].u != nil)
					s += " data-taint=\"1\"";
		}
		if(st != nil && pst != nil && (nd.name == "svg" || nd.name == "symbol" || nd.name == "marker") && st.overflowx == Style->Ovisible)
			css += ";overflow:visible";
		if(st != nil && pst != nil && st.blend != 0)
			css += ";mix-blend-mode:" + blendnames[st.blend];
		if(st != nil && pst != nil && st.ctx & Style->SCisolate)
			css += ";isolation:isolate";
		if(masktype != "")
			css += ";mask-type:" + masktype;
		if(css != nil) {
			(cv, cd) := extpaint(d, plainurl(css[1:]));
			s += " style=\"" + xmlesc(cv) + "\"";
			def += cd;
		}
		s = def + s;
		line := "";
		if(st != nil && pst != nil && st.outlines != Style->Bnone && st.outlinew > 0)
			line = svgoutline(d, cs, n, st, mx);
		if(st == nil)
			st = pst;
		if(nd.first == 0 || nd.name == "foreignObject")
			return s + "/>" + line;
		s += ">";
		oview := svgview;
		if(nd.name == "svg")
			svgview = viewport(d, n, oview.t0, oview.t1);
		if(nd.name == "text" && !intext && cs != nil) {
			oruns := svgruns;
			(svgruns, nil) = settext(d, cs, n, 1);
			intext = 1;
			for(c := nd.first; c != 0; c = d.nodes[c].next)
				s += xmlnode(d, cs, c, st);
			intext = 0;
			svgruns = oruns;
			return s + "</g>" + line;
		}
		for(c := nd.first; c != 0; c = d.nodes[c].next)
			s += xmlnode(d, cs, c, st);
		svgview = oview;
		return s + "</" + nd.name + ">" + line;
	}
	return "";
}

# what <use> n, of style st, draws of its own document, h, where its copy is
# styled otherwise than the element is: in a tree of its own, no rule
# that needs what the element is in, or beside, matches it (SVG 2 5.6.2)
usedepth := 0;

instancemarkup(d: ref Doc, cs: ref Style->Computed, n: int, h: string, st: ref Style->St): string
{
	if(curpg == nil || curpg.doc != d || cs == nil || len h < 2 || h[0] != '#' || usedepth >= 4)
		return "";
	t := elementid(d, h[1:]);
	if(t == 0 || d.nodes[t].ns != Dom->SVG || t == n)
		return "";
	for(p := n; p != 0; p = d.nodes[p].parent)
		if(p == t)
			return "";	# (it would draw itself)
	c := style->instance(d, curpg.styles, curpg.env, cs, t, st, n);
	if(c == nil)
		return "";
	usedepth++;
	r := "";
	{
		r = xmlnode(d, c, t, st);
	} exception {
	"*" =>
		;
	}
	usedepth--;
	# its own id
	i := index(r, "<" + d.nodes[t].name);
	if(d.nodes[t].name == "text")
		i = index(r, "<g data-text");
	if(i < 0)
		return "";
	i++;
	while(i < len r && r[i] != ' ' && r[i] != '>' && r[i] != '/')
		i++;
	return r[0:i] + " id=\"_use" + string n + "\"" + layout->dropattr(r[i:], "id").t0;
}

# a paint that is a function readsvg has not (color-mix, oklch, ...), as
# the colour it is; cur is what currentcolor is
funccolour(v: string, cur: int): string
{
	i := index(v, "(");
	if(i <= 0)
		return v;
	case lower(v[0:i]) {
	"rgb" or "rgba" or "hsl" or "hsla" or "url" or "light-dark" =>
		return v;
	}
	(ok, c) := style->colorin(css->tokenize(v), cur);
	if(!ok || c == Style->Ccurrent)
		return v;
	return sys->sprint("rgba(%d,%d,%d,%g)", c >> 24 & 16rFF, c >> 16 & 16rFF, c >> 8 & 16rFF, real (c & 16rFF) / 255.0);
}

# v with the fragments its url(#...)s name decoded
plainurl(v: string): string
{
	at := 0;
	for(i := index(v, "url("); i >= 0; ) {
		for(e := i + 4; e < len v && v[e] != ')'; e++)
			;
		u := v[i:e];
		if(index(u, "#") >= 0 && index(u, "%") >= 0) {
			u = unpct(u);
			v = v[0:i] + u + v[e:];
		}
		at = i + len u;
		if((i = index(v[at:], "url(")) >= 0)
			i += at;
	}
	return v;
}

# the outline of an element of a drawing: round its bounding box, as
# browsers have it
svgoutline(d: ref Doc, cs: ref Style->Computed, n: int, st: ref Style->St, mx: array of real): string
{
	case d.nodes[n].name {
	"rect" or "circle" or "ellipse" or "line" or "path" or "polygon" or "polyline" or "text" or "g" or "image" or "use" or "a" or "foreignObject" or "svg" =>
		;
	* =>
		return "";
	}
	bb: array of real;
	if(d.nodes[n].name == "svg") {
		# one inside another: its viewport
		(x0, y0) := (real num(d.attr(n, "x")), real num(d.attr(n, "y")));
		(vw, vh) := svgview;
		if((a := d.attr(n, "width")) != nil && !pctattr(a))
			vw = real num(a);
		if((a = d.attr(n, "height")) != nil && !pctattr(a))
			vh = real num(a);
		bb = array[] of {x0, y0, x0 + vw, y0 + vh};
	} else
		bb = svgbbox(d, cs, n, 0);
	if(bb == nil)
		return "";
	z := zdpr(st);
	c := st.outlinec;
	if(c == Style->Ccurrent)
		c = st.color;
	w := real st.outlinew / z;
	o := real st.outlineoff / z + w / 2.0;
	tf := "";
	if(mx != nil)
		tf = sys->sprint(" transform=\"matrix(%g %g %g %g %g %g)\"", mx[0], mx[1], mx[2], mx[3], mx[4], mx[5]);
	(x, y, x1, y1) := (bb[0], bb[1], bb[2], bb[3]);
	if(d.nodes[n].name == "text")
		(x, y, x1, y1) = (real int x, real int y, real int x1, real int y1);
	return sys->sprint("<rect x=\"%g\" y=\"%g\" width=\"%g\" height=\"%g\"%s style=\"fill:none;stroke:#%.6x;stroke-opacity:%g;stroke-width:%g\"/>",
		x - o, y - o, x1 - x + 2.0*o, y1 - y + 2.0*o, tf, c >> 8 & 16rFFFFFF, real (c & 255) / 255.0, w);
}

# a length in a unit readsvg has not: the font's, the viewport's
givenpct(v: string): string
{
	if(v == nil)
		return "100%";
	return xmlesc(v);
}

# whether style attribute s gives prop a length in vw or vh
ofviewport(s, prop: string): int
{
	(nil, l) := sys->tokenize(s, ";");
	for(; l != nil; l = tl l) {
		(k, p) := sys->tokenize(hd l, ": \t\n");
		if(k == 2 && lower(hd p) == prop && len (v := hd tl p) > 2)
			return v[len v - 2:] == "vw" || v[len v - 2:] == "vh";
	}
	return 0;
}

unitless(v: string): int
{
	v = trim(v);
	return v != nil && (v[len v - 1] >= '0' && v[len v - 1] <= '9' || v[len v - 1] == '.') && real v != 0.0;
}

relunit(v: string): int
{
	k := len v;
	while(k > 0 && (v[k-1] >= 'a' && v[k-1] <= 'z' || v[k-1] >= 'A' && v[k-1] <= 'Z'))
		k--;
	if(k == 0 || k == len v || !(v[k-1] >= '0' && v[k-1] <= '9' || v[k-1] == '.'))
		return 0;
	case lower(v[k:]) {
	"px" or "pt" or "pc" or "in" or "cm" or "mm" or "q" =>
		return 0;
	}
	return 1;
}

rootst(d: ref Doc, cs: ref Style->Computed): ref Style->St
{
	r := d.root();
	if(r > 0 && r < len cs.st)
		return cs.st[r];
	return nil;
}

curenv(): ref Env
{
	if(curpg != nil)
		return curpg.env;
	return ref Env(1024, 768, pxscale, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0);
}

# ---- an svg's text (SVG 2 §11) ----
#
# Its characters are placed here and written as the outlines of their
# glyphs, in the page's own fonts, for readsvg to fill and stroke as any
# path: turned, stretched, clipped to, with a gradient.
Svgch: adt {
	c:	int;
	node:	int;	# the text node it is in, and the element that is in
	el:	int;
	path:	int;	# the textPath it is on, or 0
	has:	int;	# 1 x, 2 y, 4 dx, 8 dy, 16 rotate
	x, y, dx, dy, rot:	real;
	w:	real;	# how far it takes the pen
	at:	int;	# its place in the node's text
	n:	int;	# characters set with it, it the first; 0 in such a run
	px, py:	real;	# where it is set
};
svgruns: list of (int, string);	# the text element's being written: each text node's paths
intext := 0;

svgchars: array of ref Svgch;
nsvgchars: int;
svgblank: int;	# what is before is a space, or nothing

# the style and scale text is measured and outlined at: text too small
# for a face of its own size, in a drawing that magnifies it, a
# thousandfold (tiny-text-with-scaling)
textsize(st: ref Style->St): (ref Style->St, real)
{
	z := zdpr(st);
	if(st.fontsize >= 1.0 || st.fontsize <= 0.0)
		return (st, z);
	for(l := bigger; l != nil; l = tl l)
		if((hd l).t0 == st)
			return ((hd l).t1, z * (hd l).t2);
	k := 100.0 / st.fontsize;
	b := ref *st;
	b.fontsize = 100.0;
	b.letterspacing *= k;
	b.wordspacing *= k;
	if(len bigger > 16)
		bigger = nil;
	bigger = (st, b, k) :: bigger;
	return (b, z * k);
}
bigger: list of (ref Style->St, ref Style->St, real);

settext(d: ref Doc, cs: ref Style->Computed, n, draw: int): (list of (int, string), array of real)
{
	svgchars = array[32] of ref Svgch;
	nsvgchars = 0;
	svgblank = 1;
	textchars(d, cs, n, 0, 0);
	while(nsvgchars > 0 && svgchars[nsvgchars-1].c == ' ' && !preserved(cs.st[svgchars[nsvgchars-1].el]))
		nsvgchars--;
	a := reordered(d, cs, n, visual(d, cs, svgchars[0:nsvgchars]));
	svgchars = nil;
	if(len a == 0)
		return (nil, nil);
	tst0 := cs.st[n];
	vert := tst0 != nil && tst0.wmode != Style->WMhtb;
	if(vert)
		for(vi := 0; vi < len a; vi++) {
			# set down the line: along it is y, and across it x
			c := a[vi];
			(c.x, c.y, c.dx, c.dy) = (c.y, c.x, c.dy, c.dx);
			c.has = c.has & ~15 | (c.has & 5) << 1 | (c.has & 10) >> 1;
		}
	(vw, nil) := svgview;
	tlen := 0.0;
	if((v := d.attr(n, "textLength")) != nil)
		tlen = svgnum(d, cs, n, "textLength", vw);
	stretch := 1.0;
	lad := d.attr(n, "lengthAdjust") == "spacingAndGlyphs";
	# runs, and their widths
	for(i := 0; i < len a; ) {
		(st, z) := textsize(cs.st[a[i].el]);
		j := i + 1;
		if(st.letterspacing == 0.0 && st.wordspacing == 0.0 && a[i].path == 0 && !(a[i].has & 16) && (tlen <= 0.0 || lad))
			while(j < len a && a[j].node == a[i].node && a[j].has == 0 && (svgsel == nil || svgselected(a[j]) == svgselected(a[i])))
				j++;
		while(j < len a && a[j].node == a[i].node && layout->combining(a[j].c))
			a[j++].has = 0;	# (a mark is one character with its letter)
		s := "";
		for(k := i; k < j; k++)
			s[len s] = a[k].c;
		up := vert && a[i].path == 0 && uprighted(st, a[i].c);
		if(up && j > i + 1 && !layout->combining(a[i+1].c)) {
			j = i + 1;
			s = s[0:1];
		}
		a[i].n = j - i;
		a[i].w = (layout->textwidth(st, s) + st.letterspacing) / z;
		if(up) {
			(uasc, udesc, nil) := layout->textmetrics(st);
			a[i].w = (uasc + udesc + st.letterspacing) / z;
		}
		if(a[i].c == ' ')
			a[i].w += st.wordspacing / z;
		i = j;
	}
	if(tlen > 0.0) {
		(w, m) := (0.0, 0);
		for(i = 0; i < len a; i += a[i].n) {
			w += a[i].w;
			m++;
		}
		if(lad && w > 0.0)
			stretch = tlen / w;
		else if(m > 1)
			for(i = 0; i < len a; i++)
				a[i].w += (tlen - w) / real (m - 1);
	}
	# where each is, a chunk from each x or y moved for its text-anchor
	(x, y) := (0.0, 0.0);
	(from, x0) := (0, 0.0);
	path := 0;
	for(i = 0; i < len a; i += a[i].n) {
		c := a[i];
		if(i > 0 && (c.has & 3 || c.path != path)) {
			anchored(d, cs, a, from, i, x - x0);
			from = i;
			x0 = x;
		}
		if(c.path != path && c.path != 0)
			x = 0.0;
		path = c.path;
		if(c.has & 1)
			x = c.x;
		if(c.has & 2)
			y = c.y;
		if(from == i)
			x0 = x;
		x += c.dx;
		y += c.dy;
		(c.px, c.py) = (x, y);
		x += c.w * stretch;
	}
	anchored(d, cs, a, from, len a, x - x0);
	(under, over) := (array[len a] of string, array[len a] of string);
	if(vert)
		for(i = 0; i < len a; i += a[i].n) {
			(a[i].px, a[i].py) = (a[i].py, a[i].px);
			if(a[i].path == 0 && !uprighted(cs.st[a[i].el], a[i].c))
				a[i].rot += 90.0;
		}
	if(draw)
		svgdecos(d, cs, a, stretch, under, over);
	# written
	runs: list of (int, string);
	bb: array of real;
	path = 0;
	pl: list of array of real;
	(off, total) := (0.0, 0.0);
	for(i = 0; i < len a; i += a[i].n) {
		c := a[i];
		(st, z) := textsize(cs.st[c.el]);
		(asc, desc, xh) := layout->textmetrics(st);
		(asc, desc, xh) = (asc / z, desc / z, xh / z);
		up := baseline(d, cs, c.el, asc, desc, xh, st.fontsize / z);
		(px, py) := (c.px, c.py);
		ang := c.rot * Math->Pi / 180.0;
		if(c.path != 0) {
			if(c.path != path) {
				path = c.path;
				(pl, off, total) = pathalong(d, cs, path);
			}
			(ok, qx, qy, qa) := alongpath(pl, off + px + c.w/2.0);
			if(!ok)
				continue;
			ang += qa;
			px = qx - math->cos(qa)*c.w/2.0 - math->sin(qa)*py;
			py = qy - math->sin(qa)*c.w/2.0 + math->cos(qa)*py;
		}
		(co, si) := (math->cos(ang), math->sin(ang));
		if(ang == 0.0)
			(co, si) = (1.0, 0.0);
		upr := vert && c.path == 0 && uprighted(st, c.c);
		if(vert && c.path == 0 && !upr)
			up -= (asc - desc) / 2.0;	# (on the central baseline)
		px += si * up;
		py -= co * up;
		w := c.w * stretch;
		if(upr) {
			w = layout->textwidth(st, chars(a, i, c.n)) / z;
			px -= w / 2.0;
			py += asc * stretch;
		}
		if(st.visibility == Style->Vvisible || !draw) {
			bb = around(bb, px + si*asc, py - co*asc);
			bb = around(bb, px + co*w + si*asc, py + si*w - co*asc);
			bb = around(bb, px - si*desc, py + co*desc);
			bb = around(bb, px + co*w - si*desc, py + si*w + co*desc);
		}
		if(!draw)
			continue;
		s := "";
		for(k := i; k < i + c.n; k++)
			s[len s] = a[k].c;
		m := array[] of {co*stretch/z, si*stretch/z, -si/z, co/z, px, py};
		if(upr)
			m = array[] of {co/z, si/z, -si*stretch/z, co*stretch/z, px, py};
		p := layout->textpath(st, s, m, 0);
		if(p != nil) {
			ns := "";	# (not inherited, and this is the text's own)
			if(svgprop(d, cs, c.el, "vector-effect") == "non-scaling-stroke")
				ns = sys->sprint(" vector-effect=\"non-scaling-stroke %g\"", zdpr(cs.st[c.el]));
			p = "<path d=\"" + p + "\"" + ns + "/>";
		}
		p = under[i] + p + over[i];
		# (round it whichever way it is turned, for the shadows' filters)
		sbox := sys->sprint(" x=\"%g\" y=\"%g\" width=\"%g\" height=\"%g\"", px - w - 3.0*asc, py - w - 3.0*asc, 2.0*w + 6.0*asc, 2.0*w + 6.0*asc);
		tst := st;
		if(svgsel != nil && svgselected(c)) {
			(bg, nil, sst) := layout->hlcolours(st, "selection");
			back := "";
			if(bg == Style->Ccurrent)
				bg = st.color;
			if(bg & 16rFF)
				back = "<path style=\"" + svgfillof(bg) + ";stroke:none\" d=\"" + barpath(px, py, co, si, w, -asc, desc) + "\"/>";
			css := "";
			if(sst != nil) {
				if(sst.svgfill != nil && sst.svgfill != st.svgfill)
					css += ";fill:" + sst.svgfill;
				if(sst.svgstroke != nil && sst.svgstroke != st.svgstroke)
					css += ";stroke:" + sst.svgstroke;
				for(pl2 := sst.svgp; pl2 != nil; pl2 = tl pl2)
					css += ";" + (hd pl2).t0 + ":" + (hd pl2).t1;
				tst = sst;
			}
			if(css != nil)
				p = "<g style=\"" + xmlesc(css[1:]) + "\">" + p + "</g>";
			q := p;
			if(tst == st || !sameshadows(st.textshadows, tst.textshadows))	# (the text's own are over them)
				p = svgshadows(d, cs, c.el, st.textshadows, z, q, sbox) + p;
			if(tst != st && len tst.textshadows > 0)
				p = svgshadows(d, cs, c.el, tst.textshadows, z, q, sbox) + p;
			p = back + p;
		} else if(p != nil)
			p = svgshadows(d, cs, c.el, st.textshadows, z, p, sbox) + p;
		if(p == nil)
			continue;
		runs = withrun(runs, c.node, p);
	}
	# a text node with nothing to draw is nothing
	for(i = 0; i < len a; i++) {
		for(rl := runs; rl != nil && (hd rl).t0 != a[i].node; rl = tl rl)
			;
		if(rl == nil)
			runs = (a[i].node, "") :: runs;
	}
	return (runs, bb);
}

# ---- a canvas's text, filters and colours ----

nosheets: ref Styles;

# element n's style with decls over it; nil if one of them is not valid
canvasstyle(p: ref Pg, n: int, decls: string): ref Style->St
{
	if(nosheets == nil)
		nosheets = Styles.new();
	base: ref Style->St;
	if(p.computed != nil && n > 0 && n < len p.computed.st)
		base = p.computed.st[n];
	if(base == nil) {
		base = style->paper(nosheets, p.env, nil, "", 0, "font: 10px sans-serif").st;
		base.color = 16rFF;
	}
	st := style->paper(nosheets, p.env, base, "", 0, decls).st;
	(st.wmode, st.torient) = (Style->WMhtb, 0);	# (a canvas's text runs across whatever its element's does: 2d.text.writingmode)
	return st;
}

canvastext(p: ref Pg, n: int, decls, s: string, rtl: int): (array of real, string)
{
	plockp(p);
	m: array of real;
	d := "";
	{
		(m, d) = canvastext1(canvasstyle(p, n, decls), s, rtl);
	} exception {
	"*" =>
		;
	}
	pdone(p);
	return (m, d);
}

canvastext1(st0: ref Style->St, s: string, rtl: int): (array of real, string)
{
	(st, z) := textsize(st0);
	(asc, desc, xh) := layout->textmetrics(st);
	(asc, desc, xh) = (asc / z, desc / z, xh / z);
	size := st0.fontsize / zdpr(st0);
	# the em box: the ascent and descent scaled to come to it
	(ea, ed) := (asc, desc);
	if(asc + desc > 0.0)
		(ea, ed) = (asc * size / (asc + desc), desc * size / (asc + desc));
	c := array[len s] of int;
	mixed := rtl;
	for(i := 0; i < len s; i++) {
		c[i] = s[i];
		mixed |= s[i] >= 16r590;
	}
	order := array[len s] of int;
	lev := array[len s] of {* => 0};
	for(i = 0; i < len s; i++)
		order[i] = i;
	if(mixed && bidi == nil && (bidi = load Bidi Bidi->PATH) != nil)
		bidi->init();
	if(mixed && bidi != nil) {
		lev = bidi->levels(c, rtl);
		order = bidi->reorder(lev);
	}
	x := 0.0;
	d := "";
	for(i = 0; i < len s; ) {
		# a run seen one way, or a character where they are spaced
		o := order[i];
		(from, end) := (o, o + 1);
		one := st.letterspacing != 0.0 || st.wordspacing != 0.0;
		back := lev[o] & 1;
		for(j := i + 1; j < len s && lev[order[j]] == lev[o]; j++) {
			k := order[j];
			if(one && !layout->combining(s[k]))
				break;
			if(k == end)
				end++;
			else if(k == from - 1)
				from--;
			else
				break;
		}
		t := s[from:end];
		w := (layout->textwidth(st, t) + st.letterspacing) / z;
		if(one && !mixed && end < len s)	# (kerned with what follows all the same)
			w = (layout->textwidth(st, s[from:end+1]) - layout->textwidth(st, s[end:end+1]) + st.letterspacing) / z;
		if(t == " ")
			w += st.wordspacing / z;
		d += layout->textpath(st, t, array[] of {1.0/z, 0.0, 0.0, 1.0/z, x, 0.0}, back);
		x += w;
		i = j;
	}
	(x0, y0, x1, y1) := inkof(d);
	(hang, ideo) := layout->baselines(st);
	return (array[] of {x, asc, desc, ea, ed, xh, size, x0, y0, x1, y1, hang / z, ideo / z}, d);
}

# the box about a path's points (all absolute, as fonts writes them)
inkof(d: string): (real, real, real, real)
{
	(x0, y0, x1, y1) := (0.0, 0.0, 0.0, 0.0);
	n := 0;
	for(i := 0; i < len d; ) {
		if(!(d[i] >= '0' && d[i] <= '9' || d[i] == '-' || d[i] == '.')) {
			i++;
			continue;
		}
		for(j := i + 1; j < len d && (d[j] >= '0' && d[j] <= '9' || d[j] == '.' || d[j] == 'e' || d[j] == '-' && d[j-1] == 'e'); j++)
			;
		v := real d[i:j];
		if(n & 1) {
			if(n == 1 || v < y0)
				y0 = v;
			if(n == 1 || v > y1)
				y1 = v;
		} else {
			if(n == 0 || v < x0)
				x0 = v;
			if(n == 0 || v > x1)
				x1 = v;
		}
		n++;
		i = j;
	}
	return (x0, y0, x1, y1);
}

# what is in a canvas that draws elements, laid out: kept while the page
# stays as it is
drawntree(p: ref Pg, canvas: int): ref Drawn
{
	(d, c) := (p.doc, p.computed);
	if(c == nil || canvas <= 0 || canvas >= len c.st || c.st[canvas] == nil)
		return nil;
	curdoc = d;
	curpg = p;
	npics := 0;
	for(l := p.pics; l != nil; l = tl l)
		if((hd l).img != nil)
			npics++;
	k := p.drawn;
	if(k == nil || k.canvas != canvas || k.gen != d.gen || k.npics != npics || k.computed != c) {
		z := zdpr(c.st[canvas]);
		# its content box: as laid out, or its bitmap's size
		(cw, ch) := (int (real layout->canvasdim(d, canvas, "width", 300) * z), int (real layout->canvasdim(d, canvas, "height", 150) * z));
		(w, h) := (cw, ch);
		for(bl := layout->boxes(p.root, canvas); bl != nil; bl = tl bl) {
			b := hd bl;
			(w, h) = (b.w - b.bl - b.br - b.pl - b.pr, b.h - b.bt - b.bb - b.pt - b.pb);
		}
		root := layout->drawnbuild(d, c, canvas, w, h);
		if(root == nil)
			return nil;
		applypics(p, root);
		layout->foreignlay(root, w, h);
		fitimages(p, root);
		inlinesvg(p, root);
		curpg = p;
		(fw, fh) := canvasfitted(c.st[canvas].objectfit, cw, ch, w, h);
		k = p.drawn = ref Drawn(canvas, d.gen, npics, c, root, fw, fh);
	}
	return k;
}

# for element n in such a canvas, that layout's root; nil for any other
drawnboxes(p: ref Pg, root: ref Layout->Box, n: int): list of ref Layout->Box
{
	l: list of ref Layout->Box;
	plockp(p);
	{
		l = layout->boxes(root, n);
	} exception e {
	"*" =>
		pdone(p);
		raise e;
	}
	pdone(p);
	return l;
}

drawnroot(p: ref Pg, n: int): ref Layout->Box
{
	d := p.doc;
	for(n = d.nodes[n].parent; n > 0; n = d.nodes[n].parent)
		if(d.nodes[n].tag == Dom->Tcanvas && d.nodes[n].ns == Dom->HTML)
			break;
	if(n <= 0 || lower(d.attr(n, "content")) != "drawable")
		return nil;
	root: ref Layout->Box;
	plockp(p);
	(ocp, oview, oback) := (curpg, svgview, filterback);
	{
		if((k := drawntree(p, n)) != nil)
			root = k.root;
	} exception {
	"*" =>
		;
	}
	(curpg, svgview, filterback) = (ocp, oview, oback);
	pdone(p);
	return root;
}

drawnat(p: ref Pg, canvas, n: int): array of real
{
	a: array of real;
	plockp(p);
	(ocp, oview, oback) := (curpg, svgview, filterback);
	{
		c := p.computed;
		if(c != nil && canvas > 0 && n > 0 && canvas < len c.st && n < len c.st && c.st[canvas] != nil && c.st[n] != nil &&
		   (k := drawntree(p, canvas)) != nil) {
			(ok, at) := layout->drawnbox(k.root, n);
			if(ok)
				a = array[] of {real at.min.x, real at.min.y, real at.dx(), real at.dy(), zdpr(c.st[n]), real k.w, real k.h};
		}
	} exception {
	"*" =>
		a = nil;
	}
	(curpg, svgview, filterback) = (ocp, oview, oback);
	pdone(p);
	return a;
}

# A drawable element in a canvas, painted for a script to draw on it
# (HTML in canvas).  Its canvas's children are laid out here, when one is
# drawn, and not with the page: nothing of them shows but what is drawn.
Maxdrawn: con 1 << 24;	# pixels
Drawnspill: con 256;	# how far outside it what an element paints is kept, when all is asked for

drawnelement(p: ref Pg, canvas, n: int, src: array of real): (ref Image, array of real)
{
	img: ref Image;
	a: array of real;
	plockp(p);
	(ocp, oview, oback) := (curpg, svgview, filterback);
	{
		(img, a) = drawnelement1(p, canvas, n, src);
	} exception e {
	"*" =>
		sys->fprint(sys->fildes(2), "charon: drawing element %d: %s\n", n, e);
		img = nil;
	}
	(curpg, svgview, filterback) = (ocp, oview, oback);
	pdone(p);
	return (img, a);
}

drawnelement1(p: ref Pg, canvas, n: int, src: array of real): (ref Image, array of real)
{
	d := p.doc;
	c := p.computed;
	if(c == nil || canvas <= 0 || n <= 0 || canvas >= len c.st || n >= len c.st || c.st[canvas] == nil || c.st[n] == nil)
		return (nil, nil);
	k := drawntree(p, canvas);
	if(k == nil)
		return (nil, nil);
	(ok, at) := layout->drawnbox(k.root, n);
	if(!ok)
		return (nil, nil);
	z := zdpr(c.st[n]);
	r := Rect((0, 0), (at.dx(), at.dy()));
	if(len src == 4 && (src[2] <= 0.0 || src[3] <= 0.0))
		r = r.inset(-Drawnspill);
	else if(len src == 4) {
		m := 32000.0;
		for(i := 0; i < 4; i++)
			if(!(math->fabs(src[i] * z) < m))
				return (nil, nil);
		r = Rect((int math->floor(src[0]*z + 1e-4), int math->floor(src[1]*z + 1e-4)),
			(int math->ceil((src[0] + src[2])*z - 1e-4), int math->ceil((src[1] + src[3])*z - 1e-4)));
	}
	if(r.dx() <= 0 || r.dy() <= 0 || r.dx() > 32000 || r.dy() > 32000 || r.dx() * r.dy() > Maxdrawn)
		return (nil, nil);
	usebg(p);
	hl := highlit(p, 0);
	if(hl != nil)
		layout->setsel(k.root, p.doc, hl);
	img := layout->drawnpaint(k.root, n, r);
	if(hl != nil)
		layout->setsel(nil, nil, nil);
	return (img, array[] of {real at.dx() / z, real at.dy() / z, z, real r.min.x, real r.min.y, real k.w, real k.h, real c.st[n].blend});
}

# the size a canvas's bitmap, w by h, is shown at in its box, bw by bh
canvasfitted(fit, w, h, bw, bh: int): (int, int)
{
	if(w <= 0 || h <= 0 || fit == 0)
		return (bw, bh);
	(kx, ky) := (real bw / real w, real bh / real h);
	k := 1.0;	# none
	case fit {
	1 =>	k = math->fmin(kx, ky);
	2 =>	k = math->fmax(kx, ky);
	4 =>	k = math->fmin(1.0, math->fmin(kx, ky));
	}
	return (int (real w * k), int (real h * k));
}

canvasfilter(p: ref Pg, n: int, decls: string): (string, string)
{
	plockp(p);
	(t, defs) := ("", "");
	{
		curpg = p;
		st := canvasstyle(p, n, decls);
		t = filtertext(st.filter, st);
		defs = otherfilters(st.filter);
		for(i := 0; i < len st.filter; i++)
			if(st.filter[i].op == Style->Furl && len st.filter[i].u > 1 && st.filter[i].u[0] == '#' && p.computed != nil)
				defs += svgdefs(p.doc, p.computed, "url(" + st.filter[i].u + ")");
	} exception {
	"*" =>
		t = "";
	}
	pdone(p);
	return (t, defs);
}

# rgb() and its like, of no other colour: said as they always were (rgb(none none none) is #000000)
oldcolour(v: ref Css->Tok): int
{
	case lower(v.s) {
	"rgb" or "rgba" or "hsl" or "hsla" or "hwb" =>
		for(i := 0; i < len v.kids; i++)
			if(v.kids[i].kind == Css->Kident)
				return lower(v.kids[i].s) != "from";
		return 1;
	}
	return 0;
}

canvascolour(p: ref Pg, n: int, s: string): (int, int, string)
{
	cur := 16rFF;
	if(p.computed != nil && n > 0 && n < len p.computed.st && p.computed.st[n] != nil)
		cur = p.computed.st[n].color;
	v := css->tokenize(s);
	(ok, c) := style->colorin(v, cur);
	if(c == Style->Ccurrent)
		c = cur;
	if(!ok)
		return (0, 0, nil);
	(i, j) := (0, len v);
	while(i < j && v[i].kind == Css->Kws)
		i++;
	while(j > i && v[j-1].kind == Css->Kws)
		j--;
	if(j != i + 1 || v[i].kind != Css->Kfunction || oldcolour(v[i]) || (e := style->exactcolour(v[i], cur)) == nil)
		return (1, c, nil);
	return (1, c, style->exacttext(e));
}

bidi: Bidi;

textlang(d: ref Doc, n: int): string
{
	for(; n != 0; n = d.nodes[n].parent)
		if((v := d.attr(n, "lang")) != nil || (v = style->xmllang(d, n)) != nil)
			return v;
	return d.lang;
}

chars(a: array of ref Svgch, i, n: int): string
{
	s := "";
	for(k := i; k < i + n; k++)
		s[len s] = a[k].c;
	return s;
}

# p added to what node n draws
withrun(l: list of (int, string), n: int, p: string): list of (int, string)
{
	for(q := l; q != nil && (hd q).t0 != n; q = tl q)
		;
	if(q == nil)
		return (n, p) :: l;
	r := (n, (hd q).t1 + p) :: nil;
	for(q = l; q != nil; q = tl q)
		if((hd q).t0 != n)
			r = hd q :: r;
	return r;
}

# whether c stands upright on a vertical line of st (Writing Modes 4 5.1)
uprighted(st: ref Style->St, c: int): int
{
	if(st.wmode == Style->WMsrl || st.wmode == Style->WMslr || st.torient == 2)
		return 0;
	if(st.torient == 1)
		return 1;
	return c >= 16r1100 && c <= 16r11FF || c >= 16r2E80 && c <= 16rA4CF || c >= 16rA960 && c <= 16rA97F || c >= 16rAC00 && c <= 16rD7FF ||
		c >= 16rF900 && c <= 16rFAFF || c >= 16rFE30 && c <= 16rFE6F || c >= 16rFF01 && c <= 16rFF60 || c >= 16r1F000 && c <= 16r3FFFF;
}

bidictl(c: int): int
{
	return c >= 16r202A && c <= 16r202E || c >= 16r2066 && c <= 16r2069;
}

# The characters of text element n in the order they are set: a chunk
# between places given (x and y) at a time, its runs of one direction
# put in order, each still in its own (the fonts turn that over), and a
# run that is turned against its characters backwards.  What begins a
# run is marked, 32 (text-bidi-controls-anchors, tspan-opacity-mixed-direction)
reordered(d: ref Doc, cs: ref Style->Computed, n: int, a: array of ref Svgch): array of ref Svgch
{
	need := 0;
	for(i := 0; i < len a && !need; i++)
		need = a[i].c >= 16r590 && a[i].path == 0;
	st := cs.st[n];
	if(st == nil || !need && !st.dirrtl)
		return a;
	if(bidi == nil) {
		if((bidi = load Bidi Bidi->PATH) == nil)
			return a;
		bidi->init();
	}
	r := array[len a] of ref Svgch;
	nr := 0;
	for(i = 0; i < len a; ) {
		if(a[i].path != 0) {
			r[nr++] = a[i++];
			continue;
		}
		for(j := i + 1; j < len a && !(a[j].has & 3) && a[j].path == 0; j++)
			;
		c := array[j - i] of int;
		for(k := i; k < j; k++)
			c[k-i] = a[k].c;
		lv := bidi->levels(c, st.dirrtl);
		if(st.unicodebidi == Style->UBoverride || st.unicodebidi == Style->UBisolateoverride)
			lv = array[j - i] of {* => st.dirrtl != 0};
		# the runs: where each starts, in what is kept
		b := array[j - i] of ref Svgch;
		m := 0;
		at := array[j - i + 1] of int;
		rl := array[j - i] of int;
		nrun := 0;
		for(k = 0; k < j - i; k++) {
			if(bidictl(c[k])) {
				if(k + 1 < j - i && a[i+k].has && !bidictl(c[k+1])) {
					a[i+k+1].has |= a[i+k].has;	# (what was given for it is the next one's)
					(a[i+k+1].x, a[i+k+1].y, a[i+k+1].dx, a[i+k+1].dy) = (a[i+k].x, a[i+k].y, a[i+k].dx, a[i+k].dy);
				}
				continue;
			}
			x := a[i+k];
			if(nrun == 0 || rl[nrun-1] != lv[k] || x.has || x.node != b[m-1].node) {
				rl[nrun] = lv[k];
				at[nrun++] = m;
				x.has |= 32;
			}
			b[m++] = x;
		}
		at[nrun] = m;
		if(m == 0) {
			i = j;
			continue;
		}
		o := bidi->reorder(rl[0:nrun]);
		first := b[at[o[0]]];
		if(first != b[0] && b[0].has & 3) {
			(first.x, first.y) = (b[0].x, b[0].y);
			first.has |= b[0].has & 3;
			b[0].has &= ~3;
		}
		for(k = 0; k < len o; k++) {
			(q0, q1) := (at[o[k]], at[o[k]+1]);
			turn := rl[o[k]] & 1;
			for(q := q0; q < q1 && turn; q++)
				case bidi->class(b[q].c) {
				Bidi->R or Bidi->AL or Bidi->AN =>
					turn = 0;
				Bidi->L =>
					q = q1;
				}
			if(turn) {
				(h, x, y, dx, dy) := (b[q0].has, b[q0].x, b[q0].y, b[q0].dx, b[q0].dy);
				b[q0].has = 0;
				(b[q1-1].has, b[q1-1].x, b[q1-1].y, b[q1-1].dx, b[q1-1].dy) = (h, x, y, dx, dy);
				for(q = q1 - 1; q >= q0; q--)
					r[nr++] = b[q];
			} else
				for(q = q0; q < q1; q++)
					r[nr++] = b[q];
		}
		i = j;
	}
	return r[0:nr];
}

# the characters on paths in the order they are seen, each path's its own
# paragraph: they are set one by one (elsewhere a run is reordered as it
# is drawn)
visual(d: ref Doc, cs: ref Style->Computed, a: array of ref Svgch): array of ref Svgch
{
	for(i := 0; i < len a; ) {
		for(j := i + 1; j < len a && a[j].path == a[i].path; j++)
			;
		rtl := 0;
		for(k := i; k < j && a[i].path != 0; k++)
			rtl |= a[k].c >= 16r590;
		if(rtl && bidi == nil && (bidi = load Bidi Bidi->PATH) != nil)
			bidi->init();
		if(rtl && bidi != nil) {
			c := array[j - i] of int;
			for(k = i; k < j; k++)
				c[k-i] = a[k].c;
			(dir, nil) := (cs.st[a[i].el].dirrtl, d);
			o := bidi->reorder(bidi->levels(c, dir));
			b := array[j - i] of ref Svgch;
			n := 0;
			for(k = 0; k < len o; k++)
				case bidi->class(c[o[k]]) {
				Bidi->LRE or Bidi->LRO or Bidi->RLE or Bidi->RLO or Bidi->PDF or Bidi->LRI or Bidi->RLI or Bidi->FSI or Bidi->PDI =>
					;
				* =>
					b[n++] = a[i + o[k]];
				}
			r := array[i + n + len a - j] of ref Svgch;
			r[0:] = a[0:i];
			r[i:] = b[0:n];
			r[i+n:] = a[j:];
			a = r;
			j = i + n;
		}
		i = j;
	}
	return a;
}

svgsel: array of (int, int, int);	# what is selected, while it is drawn so: text nodes, from and to

svgselected(c: ref Svgch): int
{
	for(i := 0; i < len svgsel; i++) {
		(n, from, end) := svgsel[i];
		if(n == c.node && c.at >= from && c.at < end)
			return 1;
	}
	return 0;
}

# a fill of colour c, as style
svgfillof(c: int): string
{
	s := sys->sprint("fill:#%.6x", (c >> 8) & 16rFFFFFF);
	if((c & 16rFF) != 16rFF)
		s += sys->sprint(";fill-opacity:%g", real (c & 16rFF) / 255.0);
	return s;
}

sameshadows(a, b: array of ref Style->Shadow): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

# p's shadows: its shapes again, in their colours, filled and stroked
# where it is
# the fill or stroke SVG element n has, its own or inherited
svgpaint(d: ref Doc, cs: ref Style->Computed, n: int, name: string): string
{
	if(name == "fill" && cs.st[n].svgfill != nil)
		return cs.st[n].svgfill;
	if(name == "stroke" && cs.st[n].svgstroke != nil)
		return cs.st[n].svgstroke;
	for(; n != 0 && d.nodes[n].ns == Dom->SVG; n = d.nodes[n].parent)
		if((v := svgprop(d, cs, n, name)) != nil)
			return v;
	return nil;
}

ltrim(s: string): string
{
	for(i := 0; i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'); i++)
		;
	return s[i:];
}

nsvgshadow := 0;
svgshadows(d: ref Doc, cs: ref Style->Computed, n: int, l: array of ref Style->Shadow, z: real, p, sbox: string): string
{
	for(cp := n; cp > 0; cp = d.nodes[cp].parent)
		if(d.nodes[cp].name == "clipPath")
			return "";	# its geometry alone (clip-path-svg-text-css)
	paint := array[] of {svgpaint(d, cs, n, "fill"), svgpaint(d, cs, n, "stroke")};
	r := "";
	for(i := len l - 1; i >= 0; i--) {
		s := l[i];
		c := s.color;
		if(c == Style->Ccurrent)
			c = cs.st[n].color;
		# (as much of it as the fill lets through: svg-fill-opacity)
		fa := 1.0;
		if(paint[0] != nil && paint[0][0] != 'u') {
			(ok, fc) := style->colorin(css->tokenize(paint[0]), 16rFF);
			if(ok)
				fa = real (fc & 16rFF) / 255.0;
		}
		css := svgfillof(c & ~16rFF | int (real (c & 16rFF) * fa));
		# where the stroke is painted first the shadow is its alone, as
		# Blink has it (text-shadow-03)
		stroked := paint[1] != nil && paint[1] != "none";
		if(paint[0] == "none" || stroked && prefix(ltrim(svgpaint(d, cs, n, "paint-order")), "stroke"))
			css = "fill:none";
		if(stroked)
			css += sys->sprint(";stroke:#%.6x", (c >> 8) & 16rFFFFFF);
		else
			css += ";stroke:none";
		at := sys->sprint(" transform=\"translate(%g %g)\"", s.x / z, s.y / z);
		def := "";
		if(s.blur > 0.0) {
			id := "_ts" + string nsvgshadow++;
			def = "<filter id=\"" + id + "\" filterUnits=\"userSpaceOnUse\"" + sbox + sys->sprint("><feGaussianBlur stdDeviation=\"%g\"/></filter>", s.blur / z / 2.0);
			css += ";filter:url(#" + id + ")";
		}
		r += def + "<g" + at + " style=\"" + css + "\">" + p + "</g>";
	}
	return r;
}

# the lines that decorate its runs, each across all of what its element
# has on one line: under and over their glyphs, by run
Svgbar: adt {
	el:	int;
	from, end:	int;	# runs
	x0, x1, y:	real;
	co, si:	real;
};

svgdecos(d: ref Doc, cs: ref Style->Computed, a: array of ref Svgch, stretch: real, under, over: array of string)
{
	bars: list of ref Svgbar;
	last := -1;
	for(i := 0; i < len a; i += a[i].n) {
		c := a[i];
		for(e := c.el; e != 0 && d.nodes[e].ns == Dom->SVG; e = d.nodes[e].parent) {
			if(cs.st[e].decoration != 0 && cs.st[e].display != Style->Dcontents && c.path == 0) {
				for(l := bars; l != nil; l = tl l)
					if((hd l).el == e && (hd l).end == last && c.rot == 0.0 && (hd l).si == 0.0 && (hd l).y == c.py && math->fabs((hd l).x1 - c.px) < 0.01)
						break;
				if(l != nil) {
					(hd l).x1 = c.px + c.w * stretch;
					(hd l).end = i;
				} else {
					ang := c.rot * Math->Pi / 180.0;
					bars = ref Svgbar(e, i, i, c.px, c.px + c.w * stretch, c.py, math->cos(ang), math->sin(ang)) :: bars;
				}
			}
			if(d.nodes[e].name == "text")
				break;
		}
		last = i;
	}
	for(; bars != nil; bars = tl bars) {
		b := hd bars;
		st := cs.st[b.el];
		z := zdpr(st);
		(asc, nil, nil) := layout->textmetrics(st);
		sz := st.fontsize;
		t := sz / 10.0;
		(x0, x1) := (0.0, b.x1 - b.x0);
		if(st.td != nil) {
			if(st.td.thick.kind == Style->Lpx || st.td.thick.kind == Style->Lcalc)
				t = st.td.thick.resolve(sz);
			if(len st.td.inset >= 2) {
				if(st.td.inset[0].kind != Style->Lauto)
					x0 += st.td.inset[0].resolve(sz) / z;
				if(st.td.inset[1].kind != Style->Lauto)
					x1 -= st.td.inset[1].resolve(sz) / z;
			}
		}
		if(t < 1.0)
			t = 1.0;
		if(x1 <= x0)
			continue;
		col := "";
		if(st.decorationcolor != Style->Ccurrent && st.decorationcolor != st.color)
			col = svgfillof(st.decorationcolor);
		else if(b.el != a[b.from].el) {
			if((col = svgpaint(d, cs, b.el, "fill")) == nil)
				col = "#000";
			col = "fill:" + col;
		}
		if(col != "")
			col = " style=\"" + xmlesc(col) + "\"";
		off := math->ceil(t / 2.0);
		if(off < 1.0)
			off = 1.0;
		if(st.tu != nil && st.tu.off.kind != Style->Lauto)
			off = st.tu.off.resolve(sz);
		(px, py) := (b.x0 + b.co * x0, b.y + b.si * x0);
		for(k := Style->TDunder; k <= Style->TDthrough; k <<= 1)
			if(st.decoration & k) {
				y := off;
				if(k == Style->TDover)
					y = -asc - t;
				else if(k == Style->TDthrough)
					y = -asc / 3.0 - t / 2.0;
				p := "<path" + col + " d=\"" + barpath(px, py, b.co, b.si, x1 - x0, y / z, (y + t) / z) + "\"/>";
				if(k == Style->TDthrough)
					over[b.end] += p;
				else
					under[b.from] += p;
			}
	}
}

# the page's svgs with something selected in their text drawn with it
# so, for a paint; what they were before
svgselect(p: ref Pg): list of (ref Box, ref Image)
{
	svgs: list of int;
	d := p.doc;
	for(i := 0; i < len p.sel; i++) {
		(n, nil, nil) := p.sel[i];
		if(n <= 0 || n >= d.n || d.nodes[n].parent == 0 || d.nodes[d.nodes[n].parent].ns != Dom->SVG)
			continue;
		o := 0;
		for(q := d.nodes[n].parent; q != 0 && d.nodes[q].ns == Dom->SVG; q = d.nodes[q].parent)
			if(d.nodes[q].name == "svg")
				o = q;
		if(o != 0 && (svgs == nil || hd svgs != o))
			svgs = o :: svgs;
	}
	old: list of (ref Box, ref Image);
	for(; svgs != nil; svgs = tl svgs)
		for(l := layout->boxes(p.root, hd svgs); l != nil; l = tl l) {
			b := hd l;
			if(b.kind != Layout->Kreplaced || b.img == nil)
				continue;
			w := b.w - b.bl - b.br - b.pl - b.pr;
			h := b.h - b.bt - b.bb - b.pt - b.pb;
			(ex, ey) := layout->svgext(b);
			old = (b, b.img) :: old;
			(curpg, filterback, svgsel) = (p, 0, p.sel);
			img := svgdrawn(svgmarkup(d, p.computed, b.node, w, h, ex, ey, b.st));
			svgsel = nil;
			if(img != nil)
				b.img = img;
		}
	return old;
}

barpath(x, y, co, si, w, y0, y1: real): string
{
	return sys->sprint("M%g %gL%g %gL%g %gL%g %gZ", x - si*y0, y + co*y0, x + co*w - si*y0, y + si*w + co*y0,
		x + co*w - si*y1, y + si*w + co*y1, x - si*y1, y + co*y1);
}

preserved(st: ref Style->St): int
{
	return st.whitespace == Style->Wpre || st.whitespace == Style->Wprewrap;
}

# whether element n's text is moved for a text-anchor of its own or above
anchors(d: ref Doc, cs: ref Style->Computed, n: int): int
{
	v := "";
	for(p := n; p != 0 && d.nodes[p].ns == Dom->SVG && v == nil; p = d.nodes[p].parent)
		v = svgprop(d, cs, p, "text-anchor");
	return v == "middle" || v == "end" || cs.st[n].dirrtl;
}

anchored(d: ref Doc, cs: ref Style->Computed, a: array of ref Svgch, from, end: int, w: real)
{
	v := "";
	for(p := a[from].el; p != 0 && d.nodes[p].ns == Dom->SVG && v == nil; p = d.nodes[p].parent)
		v = svgprop(d, cs, p, "text-anchor");
	k := 0.0;
	rtl := 0;
	for(p = a[from].el; p != 0 && d.nodes[p].ns == Dom->SVG; p = d.nodes[p].parent)
		if(d.nodes[p].name == "text") {
			rtl = cs.st[p].dirrtl;
			break;
		}
	case v {
	"middle" =>	k = w / 2.0;
	"end" =>
		if(!rtl)
			k = w;
	* =>
		if(rtl)
			k = w;	# (its start is its right)
	}
	if(k != 0.0)
		for(i := from; i < end; i++)
			a[i].px -= k;
}

# how far up its characters go for its dominant-baseline and baseline-shift
baseline(d: ref Doc, cs: ref Style->Computed, n: int, asc, desc, xh, fs: real): real
{
	v := svgprop(d, cs, n, "alignment-baseline");
	for(p := n; p != 0 && d.nodes[p].ns == Dom->SVG && (v == nil || v == "auto" || v == "baseline"); p = d.nodes[p].parent)
		v = svgprop(d, cs, p, "dominant-baseline");
	up := 0.0;
	case v {
	"middle" =>	up = -xh / 2.0;
	"central" =>	up = -(asc - desc) / 2.0;
	"hanging" =>	up = -0.8 * asc;
	"text-before-edge" or "before-edge" or "text-top" =>	up = -asc;
	"text-after-edge" or "after-edge" or "text-bottom" or "ideographic" =>	up = desc;
	"mathematical" =>	up = -asc / 2.0;
	}
	# (each of the spans it is in shifts it)
	for(p = n; p != 0 && d.nodes[p].ns == Dom->SVG && d.nodes[p].name != "text"; p = d.nodes[p].parent)
		if(p >= len cs.st || cs.st[p] == nil || cs.st[p].display != Style->Dcontents)
			case v = svgprop(d, cs, p, "baseline-shift") {
			"super" =>	up += fs / 3.0;
			"sub" =>	up -= fs / 5.0;
			* =>
				if(v != nil && v != "baseline")
					up += svgnum(d, cs, p, "baseline-shift", fs);
			}
	return up;
}

textchars(d: ref Doc, cs: ref Style->Computed, n, path, depth: int)
{
	if(depth > 32 || n >= len cs.st || (st := cs.st[n]) == nil || st.display == Style->Dnone)
		return;
	nd := d.nodes[n];
	if(nd.name == "textPath")
		path = n;
	start := nsvgchars;
	keep := preserved(st) || d.attr(n, "xml:space") == "preserve";
	for(c := nd.first; c != 0; c = d.nodes[c].next) {
		k := d.nodes[c];
		if(k.kind == Dom->Element && k.ns == Dom->SVG)
			case k.name {
			"tspan" or "textPath" or "a" or "switch" =>
				textchars(d, cs, c, path, depth + 1);
			}
		if(k.kind != Dom->Text)
			continue;
		t := k.text;
		if((ct := layout->textcase(st, t, svgblank || nsvgchars == 0, textlang(d, n))) != t)
			t = ct;
		for(i := 0; i < len t; i++) {
			ch := t[i];
			if(ch == '\n' || ch == '\t' || ch == '\r')
				ch = ' ';
			if(ch == ' ' && !keep && svgblank)
				continue;
			svgblank = ch == ' ';
			if(nsvgchars >= len svgchars) {
				b := array[2 * len svgchars] of ref Svgch;
				b[0:] = svgchars;
				svgchars = b;
			}
			svgchars[nsvgchars++] = ref Svgch(ch, c, n, path, 0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, i, 0, 0.0, 0.0);
		}
	}
	if(st.display == Style->Dcontents)
		return;	# its own attributes are not there
	(vw, vh) := svgview;
	names := array[] of {"x", "y", "dx", "dy", "rotate"};
	lasty := "";
	for(i := 0; i < len names; i++) {
		v := d.attr(n, names[i]);
		if(v == nil || path == n && i < 2)
			continue;
		(nil, l) := sys->tokenize(v, " ,\t\r\n");
		basis := vw;
		if(i & 1)
			basis = vh;
		for(j := start; j < nsvgchars && l != nil; j++) {
			a := svgchars[j];
			if(i == 1 && j > start && !(a.has & 15) && hd l == lasty && !anchors(d, cs, n)) {
				l = tl l;
				continue;	# where the line is anyway
			}
			lasty = hd l;
			r := attrnum(hd l, d, cs, n, basis);
			if(i != 4 || tl l != nil)	# (the last rotation is the rest's too)
				l = tl l;
			if(a.has & 1 << i)
				continue;	# an element inside has said
			a.has |= 1 << i;
			case i {
			0 =>	a.x = r;
			1 =>	a.y = r;
			2 =>	a.dx = r;
			3 =>	a.dy = r;
			4 =>	a.rot = r;
			}
		}
	}
}

# one of a list of lengths in n's attribute
attrnum(v: string, d: ref Doc, cs: ref Style->Computed, n: int, basis: real): real
{
	if(pctattr(v))
		return real v * basis / 100.0;
	(ok, r) := svglength(v, d, cs, n);
	if(!ok)
		return 0.0;
	return r;
}

# the path a textPath names, as polylines, where the text begins along
# it, and its length
pathalong(d: ref Doc, cs: ref Style->Computed, n: int): (list of array of real, real, real)
{
	h := d.attr(n, "href");
	if(h == nil)
		h = d.attr(n, "xlink:href");
	t := 0;
	data := d.attr(n, "path");
	(po, nil) := shape->pathdata(data);
	if(po == nil || po.n == 0)
		data = nil;	# (an error, or empty: what its href names)
	h = trim(h);
	if(data == nil) {
		if(h == nil || h[0] != '#' || (t = elementid(d, h[1:])) == 0 || d.nodes[t].name != "path")
			return (nil, 0.0, 0.0);
		data = svgprop(d, cs, t, "d");
	}
	for(p := t; p != 0; p = d.nodes[p].parent)
		if(p < len cs.st && cs.st[p] != nil && cs.st[p].cvis == 2)
			return (nil, 0.0, 0.0);	# skipped contents (content-visibility-svg-forced-layout)
	(o, nil) := shape->pathdata(data);
	if(o != nil && t != 0 && t < len cs.st && cs.st[t] != nil && (m := svgmatrix(d, cs, t)) != nil)
		o = o.map(m);
	if(o == nil)
		return (nil, 0.0, 0.0);
	pl := o.flat();
	total := 0.0;
	for(l := pl; l != nil; l = tl l)
		for(i := 2; i + 1 < len hd l; i += 2)
			total += math->hypot((hd l)[i] - (hd l)[i-2], (hd l)[i+1] - (hd l)[i-1]);
	off := 0.0;
	if((v := d.attr(n, "startOffset")) != nil)
		off = attrnum(v, d, cs, n, total);
	if(t != 0 && v != nil && !pctattr(v) && off != 0.0 && (lv := trim(d.attr(t, "pathLength"))) != nil && (lv[0] >= '0' && lv[0] <= '9' || lv[0] == '.' || lv[0] == '+'))
		if(real lv > 0.0)
			off *= total / real lv;
		else if(off > 0.0)
			off = total + 1e6;	# (any length along it is past its end)
		else
			off = -1e6;
	if(trim(d.attr(n, "side")) == "right") {
		# the other side: along it from its end
		rl: list of array of real;
		for(; pl != nil; pl = tl pl) {
			p := hd pl;
			q := array[len p] of real;
			for(k := 0; k + 1 < len p; k += 2)
				(q[len p - 2 - k], q[len p - 1 - k]) = (p[k], p[k+1]);
			rl = q :: rl;
		}
		pl = rl;
	}
	return (pl, off, total);
}

# the point s along it, and which way it goes there
alongpath(pl: list of array of real, s: real): (int, real, real, real)
{
	if(s < 0.0)
		return (0, 0.0, 0.0, 0.0);
	for(; pl != nil; pl = tl pl) {
		p := hd pl;
		for(i := 2; i + 1 < len p; i += 2) {
			(dx, dy) := (p[i] - p[i-2], p[i+1] - p[i-1]);
			w := math->hypot(dx, dy);
			if(w > 0.0 && s <= w)
				return (1, p[i-2] + dx*s/w, p[i-1] + dy*s/w, math->atan2(dy, dx));
			s -= w;
		}
	}
	return (0, 0.0, 0.0, 0.0);
}

# a foreignObject's content as a picture, and where it goes: an
# image's attributes; "" for nothing to show
Maxforeign: con 4000;

foreignpic(d: ref Doc, cs: ref Style->Computed, n: int): string
{
	b := svgbbox(d, cs, n, 0);
	if(d.nodes[n].first == 0 || curpg == nil || curpg.doc != d || b == nil)
		return "";
	z := zdpr(cs.st[n]);
	(w, h) := (int ((b[2] - b[0])*z), int ((b[3] - b[1])*z));
	if(w <= 0 || h <= 0 || w > Maxforeign || h > Maxforeign)
		return "";
	(p, oview, oback) := (curpg, svgview, filterback);
	root := layout->foreignbuild(d, cs, n, w, h);
	if(root == nil)
		return "";
	applypics(p, root);
	layout->foreignlay(root, w, h);
	fitimages(p, root);
	inlinesvg(p, root);
	(curpg, svgview, filterback) = (p, oview, oback);
	usebg(p);
	r := Rect((0, 0), (w, h));
	if(cs.st[n].overflowx == Style->Ovisible)
		r = r.inset(-Foreignspill);
	img := layout->foreignpaint(root, r);
	if(img == nil)
		return "";
	return sys->sprint(" x=\"%g\" y=\"%g\" width=\"%g\" height=\"%g\" preserveAspectRatio=\"none\" href=\"", b[0] + real r.min.x/z, b[1] + real r.min.y/z, real r.dx()/z, real r.dy()/z) +
		asdata(img) + "\"";
}
Foreignspill: con 200;	# how far past its box what overflows it is kept

hasimage(l: array of ref Style->Bg): int
{
	for(i := 0; i < len l; i++)
		if(l[i].img != nil)
			return 1;
	return 0;
}

# SVG element n's mask: a <mask>, of this document or another, or one
# made of what its layers of images cover; the property's value and
# what it needs defined
nodemask(d: ref Doc, cs: ref Style->Computed, n: int, st: ref Style->St): (string, string)
{
	if(len st.mask == 1 && (u := layout->bgurl(st.mask[0].img)) != nil) {
		if(u[0] == '#')
			return ("url(" + u + ")", "");
		(id, x) := extmask(curpg, u, "mask");
		if(id != nil)
			return ("url(#" + id + ")", x);
		pic := picof(curpg, u);
		if(pic != nil && pic.img == nil && pic.svg == nil || pic == nil && !mayload(d.url, u))
			return ("none", "");	# one image, that cannot be had: no mask (bad-mask-image-svg-2)
	}
	f := svgbbox(d, cs, n, 0);
	if(f == nil || f[2] <= f[0] || f[3] <= f[1])
		return ("none", "");
	if(curpg != nil)
		usebg(curpg);
	w := strokeof(d, cs, n) / 2.0;
	# in the display's pixels, as the style's lengths are (mask-image-svg-gradient-zoomed)
	z := zdpr(st);
	b := array[] of {(f[0] - w)*z, (f[1] - w)*z, (f[2] + w)*z, (f[3] + w)*z};
	masks: list of (string, ref Image);
	for(i := 0; i < len st.mask; i++)
		if((u = layout->bgurl(st.mask[i].img)) != nil && u[0] == '#') {
			(x, y) := (int math->floor(b[0] + 0.01), int math->floor(b[1] + 0.01));
			(dx, dy) := (int math->ceil(b[2] - 0.01) - x, int math->ceil(b[3] - 0.01) - y);
			if(dx <= 0 || dy <= 0 || dx > 4096 || dy > 4096 || (m := elementid(d, u[1:])) == 0 || d.nodes[m].name != "mask")
				continue;
			body := sys->sprint("<rect x=\"%g\" y=\"%g\" width=\"%g\" height=\"%g\" fill=\"#fff\" data-bbox=\"%g %g %g %g\"%s mask=\"url(%s)\"/>",
				real x/z, real y/z, real dx/z, real dy/z, f[0], f[1], f[2], f[3], maskmode(st.mask[i].mode), xmlesc(u));
			im := svgdrawn(sys->sprint("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\" viewBox=\"%g %g %g %g\">", dx, dy, real x/z, real y/z, real dx/z, real dy/z) +
				body + svgdefs(d, cs, body) + "</svg>");
			if(im != nil)
				masks = (u, im) :: masks;
		}
	(vw, vh) := svgview;
	(img, at) := layout->svgmask(st, array[] of {f[0]*z, f[1]*z, f[2]*z, f[3]*z}, b, array[] of {0.0, 0.0, vw*z, vh*z}, masks);
	if(img == nil)
		return ("none", "");
	pos := sys->sprint("x=\"%g\" y=\"%g\" width=\"%g\" height=\"%g\"", real at.x/z, real at.y/z, real img.r.dx()/z, real img.r.dy()/z);
	id := "_mask" + string n;
	return ("url(#" + id + ")", "<mask id=\"" + id + "\" maskUnits=\"userSpaceOnUse\" mask-type=\"alpha\" " + pos +
		"><image " + pos + " preserveAspectRatio=\"none\" href=\"" + asdata(img) + "\"/></mask>");
}

# A presentation attribute's var()s, from the custom properties the
# element has: the drawing is made from markup, where they mean
# nothing.  Stripe's Sign in button, an svg whose rects are filled
# var(--hds-color-text-solid) and var(--hds-color-surface-bg-quiet),
# was drawn black.
attrvars(v: string, st: ref Style->St): string
{
	if(st == nil || index(v, "var(") < 0)
		return v;
	t := css->tokenize(v);
	(r, ok) := substvars(t, st.vars, 0);
	if(!ok)
		return v;
	return css->tostring(r);
}

substvars(t: array of ref Css->Tok, vars: ref Style->Vars, depth: int): (array of ref Css->Tok, int)
{
	if(depth > 16)
		return (nil, 0);	# a cycle
	r: list of ref Css->Tok;
	n := 0;
	for(i := 0; i < len t; i++) {
		k := t[i];
		if(k.kind == Css->Kfunction && lower(k.s) == "var") {
			(sub, ok) := varvalue(k.kids, vars, depth);
			if(!ok)
				return (nil, 0);
			for(j := 0; j < len sub; j++) {
				r = sub[j] :: r;
				n++;
			}
			continue;
		}
		if(k.kids != nil) {
			(kids, ok) := substvars(k.kids, vars, depth);
			if(!ok)
				return (nil, 0);
			k = ref *k;
			k.kids = kids;
		}
		r = k :: r;
		n++;
	}
	a := array[n] of ref Css->Tok;
	for(; r != nil; r = tl r)
		a[--n] = hd r;
	return (a, 1);
}

# var(--name [, fallback]): the property's value, else the fallback
varvalue(args: array of ref Css->Tok, vars: ref Style->Vars, depth: int): (array of ref Css->Tok, int)
{
	i := 0;
	while(i < len args && args[i].kind == Css->Kws)
		i++;
	if(i >= len args || args[i].kind != Css->Kident || len args[i].s < 2 || args[i].s[0:2] != "--")
		return (nil, 0);
	name := args[i].s;
	i++;
	while(i < len args && args[i].kind == Css->Kws)
		i++;
	if(vars != nil && (v := vars.get(name)) != nil)
		return substvars(v, vars, depth + 1);
	if(i < len args && args[i].kind == Css->Kcomma)
		return substvars(args[i+1:], vars, depth + 1);
	return (nil, 0);
}

xmlesc(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'<' => r += "&lt;";
		'>' => r += "&gt;";
		'&' => r += "&amp;";
		'"' => r += "&quot;";
		* => r[len r] = s[i];
		}
	return r;
}

replacedboxes(b: ref Box, acc: list of ref Box): list of ref Box
{
	if(b.kind == Layout->Kreplaced && b.url != nil && !(b.node != 0 && curdoc != nil && (curdoc.nodes[b.node].tag == Dom->Tiframe || curdoc.nodes[b.node].tag == Dom->Tframe)))
		acc = b :: acc;
	for(i := 0; i < len b.kids; i++)
		acc = replacedboxes(b.kids[i], acc);
	if(b.orth != nil)
		acc = replacedboxes(b.orth, acc);
	return acc;
}

carryimages(p: ref Pg, old, new: ref Box)
{
	curdoc = nil;	# frames' pictures carry over too; loadframes checks their size
	imgs: list of ref Box;
	for(l := replacedboxes(old, nil); l != nil; l = tl l)
		if((hd l).img != nil)
			imgs = hd l :: imgs;
	for(l = replacedboxes(new, nil); l != nil; l = tl l)
		for(i := imgs; i != nil; i = tl i)
			if((hd i).url == (hd l).url) {
				b := hd l;
				b.img = (hd i).img;
				b.alien = (hd i).alien;
				if(!isframe(p, b) && (b.st == nil || (b.st.framesizing & 3) == 0)) {
					b.iw = (hd i).iw;	# its natural size, which its pixels need not be
					b.ih = (hd i).ih;
				}	# else a frame sized by its document: the build's
				b.text = nil;
				break;
			}
}

decodeimage(data: array of byte, ctype, url: string): ref Image
{
	(img, nil) := decodeimage2(data, ctype, url);
	return img;
}

# An image decoded, turned as its EXIF orientation says (CSS Images 3
# §5.3, image-orientation: from-image), and as it was stored if that
# turned it
decodeimage2(data: array of byte, ctype, url: string): (ref Image, ref Image)
{
	(img, raw, nil, nil) := decodeimage3(data, ctype, url, 0, 0);
	return (img, raw);
}

# The same, perhaps decoded smaller than it is, but no smaller than
# minw by minh (0 by 0 is all of it): a JPEG by its IDCT's scaling,
# which costs a quarter of the time for a photograph several times
# the screen's width (NASA's front page decoded 24 megapixels for a
# card 400 wide).  With the image's own size, turned.
decodeimage3(data: array of byte, ctype, url: string, minw, minh: int): (ref Image, ref Image, int, int)
{
	o := 1;
	if(imgload != nil)
		o = imgload->orientation(data);
	if(o > 1)
		minw = minh = 0;	# kept as stored too (raw): all of it
	(img, nw, nh) := decodeimage1(data, ctype, url, minw, minh);
	if(img == nil)
		return (nil, nil, 0, 0);
	if(o <= 1)
		return (img, nil, nw, nh);
	if((t := imgload->orient(img, o)) == nil)
		return (img, nil, nw, nh);
	return (t, img, t.r.dx(), t.r.dy());
}

decodeimage1(data: array of byte, ctype, url: string, minw, minh: int): (ref Image, int, int)
{
	if((minw > 0 || minh > 0) && jpegscaled != nil && imageremap != nil &&
	   len data > 4 && data[0] == byte 16rFF && data[1] == byte 16rD8) {
		{
			(raw, w, h, err) := jpegscaled->scaled(data, minw, minh);
			if(raw != nil && err == nil) {
				tosrgb(data, raw, ctype);
				(img, nil) := imageremap->remap(raw, display, 0);
				if(img != nil)
					return (img, w, h);
			}
		} exception e {
		"*" =>
			sys->fprint(sys->fildes(2), "charon: %s: jpeg: %s\n", url, e);
		}
		return (nil, 0, 0);
	}
	img := decodeimage0(data, ctype, url);
	if(img == nil)
		return (nil, 0, 0);
	return (img, img.r.dx(), img.r.dy());
}

# a picture whose file has a colour profile (a phone's photograph is
# Display P3's), as sRGB, or as Display P3 where the type ends in INP3
INP3: con "\u0001p3";
tosrgb(data: array of byte, raw: ref RImagefile->Rawimage, ctype: string)
{
	if(icc != nil && (x := icc->ofimage(data)) != nil) {
		if(len ctype >= len INP3 && ctype[len ctype - len INP3:] == INP3)
			x = icc->top3(x);
		icc->apply(x, raw);
	}
}

# an svg's env(--name, fallback), what whoever shows it may give it (CSS
# Linked Parameters 1): nobody does here, so each is its fallback
linkparams(data: array of byte): array of byte
{
	for(i := 0; i + 6 < len data; i++)
		if(data[i+3] == byte '(' && data[i] == byte 'e' && data[i+1] == byte 'n' && data[i+2] == byte 'v' && data[i+3] == byte '(' && data[i+4] == byte '-')
			break;
	if(i + 6 >= len data)
		return data;
	s := string data;
	r := "";
	for(;;) {
		if((j := index(s, "env(--")) < 0)
			break;
		r += s[0:j];
		depth := 1;
		c := 0;
		for(k := j + 4; k < len s; k++) {
			if(s[k] == '(')
				depth++;
			else if(s[k] == ')' && --depth == 0)
				break;
			else if(s[k] == ',' && c == 0)
				c = k + 1;
		}
		if(k >= len s)
			break;
		if(c != 0)
			r += s[c:k];
		s = s[k+1:];
	}
	return array of byte (r + s);
}

svgspare: Svgimage;	# one loaded while there is a /dis to load it from, and its lock
svgsparel: chan of int;

decodeimage0(data: array of byte, ctype, url: string): ref Image
{
	if(imgload == nil || len data < 4)
		return nil;
	# which format, and its decoder: the system's one place for that
	# (imgload).  The server's word for an SVG counts when neither the
	# data nor the URL gives it: an SVG has no signature to recognise.
	hint := url;
	if(prefix(lower(ctype), "image/svg"))
		hint = "image.svg";
	n := len data;
	if(n > 512)
		n = 512;
	fmt := imgload->format(data[0:n], hint);
	if(fmt == nil)
		return nil;
	# an SVG is drawn as an image: taken as that, not as bytes made an
	# image again a pixel at a time (one of 4096 by 4096 was seconds of
	# a PC's time and minutes of a board's).  An instance each, as
	# reader gives: what it is drawing is in its globals
	if(fmt == "svg") {
		if((sd := load Svgimage Svgimage->PATH) != nil) {
			sd->init(bufio);
			(img, nil) := sd->image(bufio->aopen(data), display);
			return img;
		}
		if(svgspare != nil) {	# (asked for by a page's script, which has no modules to load)
			svgsparel <-= 1;
			{
				(img, nil) := svgspare->image(bufio->aopen(data), display);
				<-svgsparel;
				return img;
			} exception e {
			"*" =>
				<-svgsparel;
				raise e;
			}
		}
	}
	(rd, nil) := imgload->reader(fmt);
	if(rd == nil || imageremap == nil) {
		(img, nil) := imgload->readimagedata(data, hint);	# formats it reads itself (PPM)
		return img;
	}
	# a decoder that faults on one image costs that image, not the page
	{
		(raw, err) := rd->read(bufio->aopen(data));
		if(raw == nil || err != nil && err != "truncated")
			return nil;	# (one cut short shows what there is of it)
		tosrgb(data, raw, ctype);
		(img, nil) := imageremap->remap(raw, display, 0);
		return img;
	} exception e {
	"*" =>
		sys->fprint(sys->fildes(2), "charon: %s: %s: %s\n", url, fmt, e);
		return nil;
	}
}

issvg(data: array of byte, ctype, url: string): int
{
	if(prefix(lower(ctype), "image/svg"))
		return 1;
	n := len data;
	if(n > 512)
		n = 512;
	return imgload->format(data[0:n], url) == "svg";
}

# ---- fetching ----

NFETCH: con 6;	# fetches at once, as browsers do per host

# What an image fetch says it will take, as browsers do: servers that
# choose a format by it (image CDNs) send WebP, smaller, rather than
# JPEG or PNG.  Other fetches send no Accept, which is anything.
ACCEPTIMAGE: con "image/webp,image/svg+xml,image/*,*/*;q=0.8";


# Fetch urls concurrently for the page at from, each distinct URL once,
# saying accept (if not nil) is what will do.
fetchall(from: string, urls: list of string, accept: string): list of ref Got
{
	return fetchwithin(from, urls, accept, 0);
}

# the same, what has not come in ms milliseconds left (0: waited for)
fetchwithin(from: string, urls: list of string, accept: string, ms: int): list of ref Got
{
	todo: list of string;
	n := 0;
	for(; urls != nil; urls = tl urls) {
		u := hd urls;
		if(u == nil)
			continue;
		for(t := todo; t != nil; t = tl t)
			if(hd t == u)
				break;
		if(t == nil) {
			todo = u :: todo;
			n++;
		}
	}
	if(n == 0)
		return nil;
	work := chan[n] of string;
	for(; todo != nil; todo = tl todo)
		work <-= hd todo;
	res := chan[n] of ref Got;	# (room for each: one left is not waited for)
	nw := NFETCH;
	if(nw > n)
		nw = n;
	for(i := 0; i < nw; i++)
		spawn fetcher(from, work, res, accept);
	got: list of ref Got;
	late := chan[1] of int;
	if(ms > 0)
		spawn after(late, ms);
	for(i = 0; i < n; i++)
		alt {
		g := <-res =>
			got = g :: got;
		<-late =>
			return got;
		}
	return got;
}

after(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

fetcher(from: string, work: chan of string, res: chan of ref Got, accept: string)
{
	for(;;) alt {
	u := <-work =>
		(data, ctype, err, final) := fetchfinal(from, u, accept);
		res <-= ref Got(u, data, ctype, err, final);
	* =>
		return;
	}
}

# whether what came for url is of another origin than page's
elsewhere(got: list of ref Got, url, page: string): int
{
	for(; got != nil; got = tl got)
		if((hd got).url == url && (hd got).final != nil) {
			if(url != (hd got).final && (prefix(url, "http:") || prefix(url, "https:")))
				return 1;	# (sent on: by whom is not known here)
			url = (hd got).final;
		}
	return (hostof(url) != hostof(page)) && (prefix(url, "http:") || prefix(url, "https:"));
}

# scheme and host, with its port
hostof(url: string): string
{
	for(i := 0; i < len url; i++)
		if(url[i] == '/' && i + 1 < len url && url[i+1] == '/') {
			for(i += 2; i < len url && url[i] != '/' && url[i] != '?' && url[i] != '#'; i++)
				;
			break;
		}
	return lower(url[0:i]);
}

fetched(got: list of ref Got, url: string): (array of byte, string, string)
{
	for(; got != nil; got = tl got)
		if((hd got).url == url)
			return ((hd got).data, (hd got).ctype, (hd got).err);
	return (nil, nil, "not fetched");
}

fetch(url: string): (array of byte, string, string)
{
	(data, ctype, err, nil) := fetchfinal(nil, url, nil);
	return (data, ctype, err);
}

REFUSED: con "the page's Content Security Policy does not let it be had";

# an image for p, if its policies let it have it
fetchimage(p: ref Pg, url: string): (array of byte, string, string, string)
{
	d := p.doc;
	if(d.policies == nil)
		return fetchimage1(url);
	what := picturesrc(d, "img-src", url);
	if(!csp->url(d, what, 0, url, 0))
		return (nil, nil, REFUSED, url);
	(data, ctype, err, final) := fetchimage1(url);
	if(final != nil && final != url && !csp->led(d, what, 0, url, final))
		return (nil, nil, REFUSED, url);
	return (data, ctype, err, final);
}

fetchimage1(url: string): (array of byte, string, string, string)
{
	(scheme, nil) := splitscheme(url);
	if(scheme != "http" && scheme != "https" || hasmods(url))	# (not kept: what it may have depends on who asks)
		return fetchfinal(nil, url, ACCEPTIMAGE);
	if((c := cachedimage(url)) != nil)
		return (c.data, c.ctype, nil, c.final);
	(data, ctype, err, final, header) := webfsh(url, "GET", nil, nil, ACCEPTIMAGE);
	if(err == nil && len data > 0 && !nostore(header))
		keepimage(url, data, ctype, final);
	return (data, ctype, err, final);
}

picpixels(p: ref Pg, n: int, u: string, w, h, stored: int): (ref Image, ref Image, int, int, int, ref Image)
{
	none: (ref Image, ref Image, int, int, int, ref Image);
	none.t2 = none.t3 = none.t4 = 0;
	d := p.doc;
	if(n > 0 && d.nodes[n].ns == Dom->SVG)
		u = imagehref(d, n);
	else if(n > 0) {
		u = nil;
		if(p.root != nil)
			for(l := p.boxes(n); l != nil; l = tl l)
				if((hd l).url != nil)
					u = (hd l).url;
		if(u == nil && (src := layout->imgsrc(d, n)) != nil)
			u = d.encquery(style->resolveurl(d.url, src));
	}
	if(u == nil)
		return none;
	pic := picof(p, u);
	if(pic == nil) {
		if(!mayload(p.url, u))
			return none;
		(data, ctype, err, final) := fetchimage(p, u);
		pic = picture(u, data, ctype, err);
		pic.final = final;
	}
	if(pic.img == nil && pic.svg == nil)
		return none;
	# (what another origin redirected here is that origin's answer too)
	readable := mayread(p.url, pic.final) && mayread(p.url, u);
	if(!readable && n > 0 && d.hasattr(n, "crossorigin")) {
		# (what is shown was not asked for in CORS mode: asked for again)
		cors := "anonymous";
		if(lower(d.attr(n, "crossorigin")) == "use-credentials")
			cors = "use-credentials";
		(data, ctype, err, final) := fetchfinal(p.url, u + "\u0001cors=" + cors + "\u0001base=" + p.url, ACCEPTIMAGE);
		if(err == nil) {
			c := picture(u, data, ctype, err);
			if(c.img != nil || c.svg != nil) {
				pic = c;
				pic.final = final;
				readable = 1;
			}
		}
	}
	dlk <-= 1;
	(img, raw) := (pic.img, pic.raw);
	wide: ref Image;	# in Display P3, if its file's colours are other than sRGB's
	{
		if(pic.svg != nil) {
			if(w > 0 && h > 0)
				(img, raw) = decodeimage2(layout->svgresize(pic.svg, w, h), "image/svg+xml", nil);
		} else if(pic.data != nil)
			(img, raw) = decodeimage2(pic.data, pic.ctype, pic.url);
		if(pic.svg == nil && pic.data != nil && icc != nil && icc->ofimage(pic.data) != nil) {
			wraw: ref Image;
			(wide, wraw) = decodeimage2(pic.data, pic.ctype + INP3, pic.url);
			if(stored && raw != nil)
				wide = wraw;
		}
	} exception {
	"*" =>
		;
	}
	<-dlk;
	if(!readable)
		raw = nil;
	return (img, raw, readable, pic.nw, pic.nh, wide);
}

mayread(from, final: string): int
{
	(scheme, nil) := splitscheme(final);
	case scheme {
	"data" =>
		return 1;
	"http" or "https" =>
		return urlorigin(final) == urlorigin(from);
	"file" =>
		# what is beside the page, as its scripts may (browser.b's grants)
		(fs, nil) := splitscheme(from);
		for(i := len from; i > 0 && from[i-1] != '/'; i--)
			;
		return fs == "file" && index(final, "/../") < 0 && prefix(final, from[0:i]);
	}
	return 0;
}

canvasimage(data: array of byte, ctype, url: string, raw: int): string
{
	if(!raw && (imgload == nil || imgload->orientation(data) <= 1) && !issvg(data, ctype, url))
		return "data:;base64," + base64->enc(data);
	(img, stored) := decodeimage2(data, ctype, url);
	if(raw && stored != nil)
		img = stored;
	if(img == nil)
		return "";
	return asdata(img);
}

# a picture as an image(6) file in a data: URL
asdata(img: ref Image): string
{
	b := array[img.r.dy() * draw->bytesperline(img.r, img.depth)] of byte;
	if(img.readpixels(img.r, b) < 0)
		return "";
	hdr := array of byte sys->sprint("%11s %11d %11d %11d %11d ", chantext(img), img.r.min.x, img.r.min.y, img.r.max.x, img.r.max.y);
	f := array[len hdr + len b] of byte;
	f[0:] = hdr;
	f[len hdr:] = b;
	return "data:;base64," + base64->enc(f);
}

chantext(img: ref Image): string
{
	c := img.chans;
	return c.text();
}

unesc(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		if(s[i] == '&') {
			t := s[i:];
			if(prefix(t, "&amp;")) {
				r[len r] = '&';
				i += 4;
				continue;
			}
			if(prefix(t, "&lt;")) {
				r[len r] = '<';
				i += 3;
				continue;
			}
			if(prefix(t, "&quot;")) {
				r[len r] = '"';
				i += 5;
				continue;
			}
		}
		r[len r] = s[i];
	}
	return r;
}

# ---- images kept ----
#
# A page's images come again on Back, Reload and the site's next page,
# and were fetched again each time (upload.wikimedia.org answered "429
# Too many requests" after a few pages).  Kept for the session, by URL,
# unless the response said no-store; up to ICACHEMAX bytes, the least
# recently used dropped first.

Cached: adt {
	url:	string;
	ctype:	string;
	data:	array of byte;
	final:	string;
};
icache: list of ref Cached;	# most recently used first
ICACHEMAX: con 64*1024*1024;
ICACHEONE: con 8*1024*1024;	# larger ones are not kept

# The cache is a list replaced whole, with no lock: two at once lose an
# entry, which is fetched again.  A lock was held for good by a fetcher
# killed, or refused memory, holding it.
cachedimage(url: string): ref Cached
{
	found: ref Cached;
	rest: list of ref Cached;
	for(l := icache; l != nil; l = tl l)
		if(found == nil && (hd l).url == url)
			found = hd l;
		else
			rest = hd l :: rest;
	if(found != nil)
		icache = found :: revc(rest);
	return found;
}

keepimage(url: string, data: array of byte, ctype, final: string)
{
	if(len data > ICACHEONE)
		return;
	keep: list of ref Cached;
	n := len data;
	for(l := icache; l != nil; l = tl l) {
		c := hd l;
		if(c.url == url)
			continue;
		if(n + len c.data > ICACHEMAX)
			continue;	# (older than everything kept: dropped)
		n += len c.data;
		keep = c :: keep;
	}
	icache = ref Cached(url, ctype, data, final) :: revc(keep);
}

revc(l: list of ref Cached): list of ref Cached
{
	r: list of ref Cached;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# Cache-Control: no-store in a response header ("Name: value" lines)
nostore(header: string): int
{
	(nil, lines) := sys->tokenize(header, "\n");
	for(; lines != nil; lines = tl lines) {
		h := lower(hd lines);
		if(prefix(h, "cache-control:") && index(h, "no-store") >= 0)
			return 1;
	}
	return 0;
}

# fetch for the page at from (nil: for no page), and the URL the
# resource came from in the end
fetchfinal(from, url, accept: string): (array of byte, string, string, string)
{
	if(hasmods(url))
		return modfetch(from, url, accept);
	if(!mayload(from, url))
		return (nil, nil, notallowed(url), url);
	(scheme, rest) := splitscheme(url);
	case scheme {
	"file" =>
		(d, c, e) := readfile(filepath(scheme, url));
		return (d, c, e, url);
	"data" =>
		(d, c, e) := dataurl(rest);
		return (d, c, e, url);
	"http" or "https" =>
		return webfs(url, "GET", nil, nil, accept);
	"" =>
		(d, c, e) := readfile(url);
		return (d, c, e, url);
	}
	return (nil, nil, "unsupported scheme: " + scheme, url);
}

# the file a file: URL (or a bare path) names
filepath(scheme, url: string): string
{
	if(scheme != "file")
		return url;
	(nil, path) := splitscheme(url);
	if(prefix(path, "//")) {
		path = path[2:];
		i := 0;
		while(i < len path && path[i] != '/')
			i++;
		path = path[i:];	# file://host/path: the host is ignored
	}
	return pctdecode(cutquery(cutfrag(path)));
}

# a file's type, from its name and its first bytes
filectype(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "text/html";	# (its error is the fetch's)
	buf := array[512] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		n = 0;
	return mimetype(path, buf[0:n]);
}

# ---- request modifiers ----
#
# A url() with cross-origin(), integrity() or referrer-policy() (CSS
# Values 5 §4.5.2) is resolved to its URL followed by its modifiers,
# each after a \x01 (Css->reqmods), with base= the style sheet's URL.
# The fetch keeps to them: a cross-origin request in CORS mode is given
# back only if the response allows the page's origin (with credentials
# for use-credentials, and no cookies for anonymous); with integrity,
# only a body one of whose digests matches (SRI); and a Referer is sent
# only as referrer-policy() asks.  With none, Charon sends no Referer.

hasmods(url: string): int
{
	for(i := 0; i < len url; i++)
		if(url[i] == 1)
			return 1;
	return 0;
}

modfetch(from, url, accept: string): (array of byte, string, string, string)
{
	(nil, fl) := sys->tokenize(url, "\u0001");
	if(fl == nil)
		return (nil, nil, "no URL", url);
	u := hd fl;
	cors, integ, refpol, base: string;
	for(fl = tl fl; fl != nil; fl = tl fl) {
		f := hd fl;
		for(i := 0; i < len f && f[i] != '='; i++)
			;
		if(i >= len f)
			continue;
		v := f[i+1:];
		case f[0:i] {
		"cors" => cors = v;
		"integrity" => integ = v;
		"referrer" => refpol = v;
		"base" => base = v;
		}
	}
	if(!mayload(from, u))
		return (nil, nil, notallowed(u), u);
	(scheme, nil) := splitscheme(u);
	if(scheme != "http" && scheme != "https") {
		(d, c, e, f) := fetchfinal(from, u, accept);
		if(e == nil && integ != nil && !sriok(integ, d))
			e = u + ": its integrity() does not match";
		return (d, c, e, f);
	}
	page := from;
	if(page == nil)
		page = base;
	if(base == nil)
		base = from;
	porigin := urlorigin(page);
	hdrs: list of string;
	if((r := referrer(refpol, base, u)) != nil)
		hdrs = "Referer: " + r :: hdrs;
	cross := cors != nil && urlorigin(u) != porigin;
	if(cross && porigin != nil)
		hdrs = "Origin: " + porigin :: hdrs;
	if(accept != nil)
		hdrs = "Accept: " + accept :: hdrs;
	(data, ctype, err, final, header) := webfsx(u, hdrs, cross && cors == "anonymous");
	if(err != nil)
		return (data, ctype, err, final);
	if(cross) {
		acao := hdrval(header, "access-control-allow-origin");
		ok := acao == porigin;
		if(cors == "anonymous" && acao == "*")
			ok = 1;
		if(cors == "use-credentials" && lower(hdrval(header, "access-control-allow-credentials")) != "true")
			ok = 0;
		if(!ok)
			return (nil, nil, u + ": the response does not allow this origin (CORS)", final);
	}
	if(integ != nil && !sriok(integ, data))
		return (nil, nil, u + ": its integrity() does not match", final);
	return (data, ctype, nil, final);
}

# A Referer for a request to u from a page or sheet at r, by policy p
# (Referrer Policy §8.3); none when no policy is said
referrer(p, r, u: string): string
{
	if(p == nil || r == nil)
		return nil;
	(rs, nil) := splitscheme(r);
	if(rs != "http" && rs != "https")
		return nil;
	full := cutfrag(r);
	ro := urlorigin(r);
	orig := ro + "/";
	same := ro == urlorigin(u);
	(us, nil) := splitscheme(u);
	down := rs == "https" && us != "https";
	case p {
	"no-referrer" =>
		return nil;
	"no-referrer-when-downgrade" =>
		if(down)
			return nil;
		return full;
	"same-origin" =>
		if(same)
			return full;
		return nil;
	"origin" =>
		return orig;
	"strict-origin" =>
		if(down)
			return nil;
		return orig;
	"origin-when-cross-origin" =>
		if(same)
			return full;
		return orig;
	"strict-origin-when-cross-origin" =>
		if(same)
			return full;
		if(down)
			return nil;
		return orig;
	"unsafe-url" =>
		return full;
	}
	return nil;
}

# scheme://host[:port] of a URL, in lower case, or nil
urlorigin(u: string): string
{
	(s, rest) := splitscheme(u);
	if(s == nil || !prefix(rest, "//"))
		return nil;
	for(i := 2; i < len rest && rest[i] != '/' && rest[i] != '?' && rest[i] != '#'; i++)
		;
	h := rest[2:i];
	for(j := len h - 1; j >= 0; j--)
		if(h[j] == '@') {
			h = h[j+1:];
			break;
		}
	return lower(s) + "://" + lower(h);
}

# a header's value from "Name: value" lines
hdrval(header, name: string): string
{
	(nil, lines) := sys->tokenize(header, "\n");
	for(; lines != nil; lines = tl lines) {
		h := hd lines;
		for(i := 0; i < len h && h[i] != ':'; i++)
			;
		if(i < len h && lower(h[0:i]) == name)
			return squash(h[i+1:]);
	}
	return nil;
}

# Subresource Integrity: a match of any digest of the strongest
# algorithm given among sha256, sha384, sha512; none of those, any body
sriok(integ: string, data: array of byte): int
{
	(nil, l) := sys->tokenize(integ, " \t\n");
	best := 0;
	for(m := l; m != nil; m = tl m)
		if((a := srialg(hd m)) > best)
			best = a;
	if(best == 0)
		return 1;
	if(data == nil)
		data = array[0] of byte;
	if(keyring == nil && (keyring = load Keyring Keyring->PATH) == nil)
		return 0;
	for(; l != nil; l = tl l) {
		if(srialg(hd l) != best)
			continue;
		h := hd l;
		v := h[7:];
		for(i := 0; i < len v; i++)
			if(v[i] == '?') {
				v = v[0:i];
				break;
			}
		d: array of byte;
		case best {
		256 =>
			d = array[Keyring->SHA256dlen] of byte;
			keyring->sha256(data, len data, d, nil);
		384 =>
			d = array[Keyring->SHA384dlen] of byte;
			keyring->sha384(data, len data, d, nil);
		512 =>
			d = array[Keyring->SHA512dlen] of byte;
			keyring->sha512(data, len data, d, nil);
		}
		if(d != nil && base64 != nil && base64->enc(d) == v)
			return 1;
	}
	return 0;
}

srialg(s: string): int
{
	if(prefix(s, "sha256-"))
		return 256;
	if(prefix(s, "sha384-"))
		return 384;
	if(prefix(s, "sha512-"))
		return 512;
	return 0;
}

# webfs's GET with headers of the caller's, cookies left out if asked:
# (body, type, error, final URL, response header)
webfsx(url: string, hdrs: list of string, nocookies: int): (array of byte, string, string, string, string)
{
	cfd := sys->open(WEBFS + "/clone", Sys->OREAD);
	if(cfd == nil)
		return (nil, nil, "no webfs at " + WEBFS + ": " + sys->sprint("%r"), url, nil);
	buf := array[32] of byte;
	n := sys->read(cfd, buf, len buf);
	if(n <= 0)
		return (nil, nil, sys->sprint("webfs clone: %r"), url, nil);
	dir := WEBFS + "/" + squash(string buf[0:n]);
	ctl := sys->open(dir + "/ctl", Sys->OWRITE);
	if(ctl == nil || sys->fprint(ctl, "url %s", url) < 0)
		return (nil, nil, sys->sprint("webfs: %r"), url, nil);
	if(nocookies)
		sys->fprint(ctl, "cookies off");
	for(; hdrs != nil; hdrs = tl hdrs)
		if(sys->fprint(ctl, "header %s", hd hdrs) < 0)
			return (nil, nil, sys->sprint("webfs: %r"), url, nil);
	bfd := sys->open(dir + "/body", Sys->OREAD);
	if(bfd == nil)
		return (nil, nil, sys->sprint("%s: %r", url), url, nil);
	data := readall(bfd);
	final := readstr(dir + "/url");
	if(final == "")
		final = url;
	ctype := readstr(dir + "/contenttype");
	status := readstr(dir + "/status");
	if(status != "" && !prefix(status, "2"))
		return (data, ctype, status, final, nil);
	header: string;
	if((hfd := sys->open(dir + "/header", Sys->OREAD)) != nil)
		header = string readall(hfd);
	return (data, ctype, nil, final, header);
}

splitscheme(u: string): (string, string)
{
	for(i := 0; i < len u; i++) {
		c := u[i];
		if(c == ':')
			return (lower(u[0:i]), u[i+1:]);
		if(!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '+' || c == '-' || c == '.'))
			break;
	}
	return ("", u);
}

cutquery(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '?')
			return s[0:i];
	return s;
}

cutfrag(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '#' || s[i] == '?')
			return s[0:i];
	return s;
}

readfile(path: string): (array of byte, string, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, nil, sys->sprint("%r"));
	data := readall(fd);
	return (data, mimetype(path, data), nil);
}

readall(fd: ref Sys->FD): array of byte
{
	return readbody(fd, 0);
}

# all of it; of a picture that is a video no more than its first frame
# (animimage(2)) can need
Maxvideo: con 4*1024*1024;
readbody(fd: ref Sys->FD, pic: int): array of byte
{
	buf := array[8192] of byte;
	n := 0;
	for(;;) {
		if(n == len buf) {
			if(pic && n >= Maxvideo && buf[0] == byte 16r1A && buf[1] == byte 16r45 && buf[2] == byte 16rDF && buf[3] == byte 16rA3)
				break;
			nb := array[2*len buf] of byte;
			nb[0:] = buf;
			buf = nb;
		}
		k := sys->read(fd, buf[n:], len buf - n);
		if(k <= 0)
			break;
		n += k;
	}
	return buf[0:n];
}

# an XML document type, parsed as XML (image/svg+xml is an image)
isxml(ctype: string): int
{
	t := lower(ctype);
	for(i := 0; i < len t; i++)
		if(t[i] == ';' || t[i] == ' ') {
			t = t[0:i];
			break;
		}
	return t == "application/xhtml+xml" || t == "application/xml" || t == "text/xml";
}

mimetype(path: string, data: array of byte): string
{
	p := lower(path);
	if(suffix(p, ".html") || suffix(p, ".htm"))
		return "text/html";
	if(suffix(p, ".xht") || suffix(p, ".xhtml"))
		return "application/xhtml+xml";
	if(suffix(p, ".xml"))
		return "application/xml";
	if(suffix(p, ".css"))
		return "text/css";
	if(suffix(p, ".txt") || suffix(p, ".b") || suffix(p, ".m"))
		return "text/plain";
	if(suffix(p, ".svg"))
		return "image/svg+xml";
	if(suffix(p, ".png") || suffix(p, ".jpg") || suffix(p, ".jpeg") || suffix(p, ".gif") || suffix(p, ".webp"))
		return "image/" + p[len p - 3:];
	if(suffix(p, ".js") || suffix(p, ".mjs"))
		return "text/javascript";
	if(suffix(p, ".json"))
		return "application/json";
	for(i := 0; i < len FILETYPES; i += 2)
		if(suffix(p, FILETYPES[i]))
			return FILETYPES[i+1];
	# anything else is HTML unless its first bytes are no text
	if(binary(data))
		return "application/octet-stream";
	return "text/html";
}

FILETYPES := array[] of {
	".ttf", "font/ttf", ".otf", "font/otf", ".woff", "font/woff", ".woff2", "font/woff2",
	".pdf", "application/pdf", ".zip", "application/zip", ".gz", "application/gzip",
	".mp3", "audio/mpeg", ".ogg", "audio/ogg", ".wav", "audio/wav", ".flac", "audio/flac",
	".mp4", "video/mp4", ".webm", "video/webm", ".y4m", "video/x-yuv4mpeg",
	".dis", "application/x-dis",
};

# a NUL or another control character that no text has among the
# first 512 bytes (as the WHATWG's sniffing has it)
binary(data: array of byte): int
{
	n := len data;
	if(n > 512)
		n = 512;
	if(n >= 3 && data[0] == byte 16rEF && data[1] == byte 16rBB && data[2] == byte 16rBF)
		return 0;
	if(n >= 2 && (data[0] == byte 16rFE && data[1] == byte 16rFF || data[0] == byte 16rFF && data[1] == byte 16rFE))
		return 0;
	for(i := 0; i < n; i++) {
		c := int data[i];
		if(c <= 16r08 || c == 16r0B || c >= 16r0E && c <= 16r1A || c >= 16r1C && c <= 16r1F)
			return 1;
	}
	return 0;
}

# data:[<mediatype>][;base64],<data>
dataurl(s: string): (array of byte, string, string)
{
	c := 0;
	while(c < len s && s[c] != ',')
		c++;
	if(c == len s)
		return (nil, nil, "malformed data: URL");
	meta := s[0:c];
	payload := s[c+1:];
	isb64 := 0;
	ctype := meta;
	if(suffix(lower(meta), ";base64")) {
		isb64 = 1;
		ctype = meta[0:len meta - 7];
	}
	if(ctype == "")
		ctype = "text/plain;charset=US-ASCII";
	if(isb64) {
		if(base64 == nil)
			return (nil, nil, "no base64 decoder");
		clean := "";
		for(i := 0; i < len payload; i++)
			if(payload[i] != ' ' && payload[i] != '\n' && payload[i] != '\t' && payload[i] != '\r')
				clean[len clean] = payload[i];
		return (base64->dec(pctdecode(clean)), ctype, nil);
	}
	return (array of byte pctdecode(payload), ctype, nil);
}

pctdecode(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '%')
			break;
	if(i == len s)
		return s;
	# decode to bytes, then to UTF-8
	b := array[len s * 3] of byte;
	n := 0;
	for(i = 0; i < len s; i++) {
		if(s[i] == '%' && i+2 < len s && hexv(s[i+1]) >= 0 && hexv(s[i+2]) >= 0) {
			b[n++] = byte (hexv(s[i+1])*16 + hexv(s[i+2]));
			i += 2;
		} else {
			u := array of byte s[i:i+1];
			b[n:] = u;
			n += len u;
		}
	}
	r := string b[0:n];
	# a character cut short at the end is one that is none: Limbo leaves it out
	for(i = n - 1; i >= 0 && n - i < 4 && (int b[i] & 16rC0) == 16r80; i--)
		;
	if(i >= 0 && (int b[i] >= 16rC0 && n - i < 2 || int b[i] >= 16rE0 && n - i < 3 || int b[i] >= 16rF0 && n - i < 4))
		r += "\uFFFD";
	return r;
}

hexv(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

# http and https through webfs (see webfs(4)): clone a connection,
# write its URL, read its body.
webfs(url, method, reqctype: string, body: array of byte, accept: string): (array of byte, string, string, string)
{
	(data, ctype, err, final, nil) := webfsh(url, method, reqctype, body, accept);
	return (data, ctype, err, final);
}

# webfs, and the response's header
webfsh(url, method, reqctype: string, body: array of byte, accept: string): (array of byte, string, string, string, string)
{
	return webfsp(url, method, reqctype, body, accept, 0, nil);
}

# what webfs is asked to fetch the body of, for a page (webfs(4) types)
SHOWN: con "text/ image/ +xml +json application/json application/xml application/javascript application/x-javascript application/ecmascript";

# What a page can be: anything Charon shows.  A link to a podcast's mp3
# was a page: all its megabytes fetched, then parsed as HTML.  A page
# that is none of these is not fetched past its header.
showable(ctype: string): int
{
	t := lower(ctype);
	for(i := 0; i < len t; i++)
		if(t[i] == ';' || t[i] == ' ') {
			t = t[0:i];
			break;
		}
	if(t == "" || prefix(t, "text/") || prefix(t, "image/") || isxml(t))
		return 1;
	if(suffix(t, "+xml") || suffix(t, "+json") || suffix(t, "/json"))
		return 1;
	case t {
	"application/javascript" or "application/x-javascript" or "application/ecmascript" =>
		return 1;
	}
	return 0;
}

# webfsh; for a page (page set), what Charon cannot show is not read,
# and for one navigated to (page 2) it is saved and opened
webfsp(url, method, reqctype: string, body: array of byte, accept: string, page: int, over: list of string): (array of byte, string, string, string, string)
{
	cfd := sys->open(WEBFS + "/clone", Sys->OREAD);
	if(cfd == nil)
		return (nil, nil, "no webfs at " + WEBFS + ": " + sys->sprint("%r"), url, nil);
	buf := array[32] of byte;
	n := sys->read(cfd, buf, len buf);
	if(n <= 0)
		return (nil, nil, sys->sprint("webfs clone: %r"), url, nil);
	id := squash(string buf[0:n]);
	dir := WEBFS + "/" + id;
	ctl := sys->open(dir + "/ctl", Sys->OWRITE);
	if(ctl == nil || sys->fprint(ctl, "url %s", url) < 0)
		return (nil, nil, sys->sprint("webfs: %r"), url, nil);
	if(accept != nil && sys->fprint(ctl, "header Accept: %s", accept) < 0)
		return (nil, nil, sys->sprint("webfs: %r"), url, nil);
	for(ol := over; ol != nil && tl ol != nil; ol = tl ol)
		;
	if(ol != nil && sys->fprint(ctl, "cookies site %s", hd ol) < 0)
		sys->fprint(ctl, "cookies off");	# (a site framed in another's has no cookies: they would say who is here)
	if(page == 1)
		sys->fprint(ctl, "types %s", SHOWN);	# (an older webfs refuses it, and fetches it all)
	if(method != "GET") {
		if(sys->fprint(ctl, "method %s", method) < 0 ||
		   reqctype != nil && sys->fprint(ctl, "header Content-Type: %s", reqctype) < 0)
			return (nil, nil, sys->sprint("webfs: %r"), url, nil);
		pfd := sys->open(dir + "/postbody", Sys->OWRITE);
		if(pfd == nil || sys->write(pfd, body, len body) != len body)
			return (nil, nil, sys->sprint("webfs postbody: %r"), url, nil);
	}
	bfd := sys->open(dir + "/body", Sys->OREAD);
	if(bfd == nil)
		return (nil, nil, sys->sprint("%s: %r", url), url, nil);
	hdr: string;
	if(page && (hfd := sys->open(dir + "/header", Sys->OREAD)) != nil)
		hdr = string readall(hfd);
	if(page && (!showable(readstr(dir + "/contenttype")) || attachment(hdr)) && prefix(readstr(dir + "/status"), "2")) {
		final := readstr(dir + "/url");
		if(final == "")
			final = url;
		t := readstr(dir + "/contenttype");
		if(page == 2) {
			(path, size, err) := download(bfd, final, hdr);
			if(err != nil)
				return (nil, t, sys->sprint("%s is %s, which Charon does not show, and it was not saved: %s", final, t, err), final, nil);
			plumbfile(path);
			return (savedpage(final, t, path, size), "text/html", nil, final, nil);
		}
		return (nil, t, sys->sprint("%s is %s, which Charon does not show", final, t), final, nil);
	}
	data := readbody(bfd, accept == ACCEPTIMAGE);
	if(page && ((st := readstr(dir + "/status")) != nil && (prefix(st, "204") || prefix(st, "205"))))
		return (nil, nil, NOCONTENT, url, nil);
	final := readstr(dir + "/url");
	if(final == "")
		final = url;	# an older webfs
	ctype := readstr(dir + "/contenttype");
	# an error's body comes too: a page shows a 404's, nothing else does
	# (and what its header says of it: a 404's policies, and who may frame it, hold for it)
	header := hdr;
	if(header == nil && (hf := sys->open(dir + "/header", Sys->OREAD)) != nil)
		header = string readall(hf);
	status := readstr(dir + "/status");
	if(status != "" && !prefix(status, "2") && !(accept == ACCEPTIMAGE && prefix(ctype, "image/") && len data > 0))	# (a picture is shown whatever came with it)
		return (data, ctype, status, final, header);
	return (data, ctype, nil, final, header);
}

# ---- downloads ----

# A body saved under the name the server gives it (Content-Disposition)
# or the last element of its URL, made safe for a file name, in
# $home/Downloads if there is one, else /tmp; never over a file already
# there.  The path, the size, or an error.
download(bfd: ref Sys->FD, url, header: string): (string, big, string)
{
	dir := "/tmp";
	home := readstr("/env/home");
	if(home != "") {
		(ok, d) := sys->stat(home + "/Downloads");
		if(ok >= 0 && (d.mode & Sys->DMDIR))
			dir = home + "/Downloads";
	}
	name := safename(dispositionname(header));
	if(name == "")
		name = safename(urlname(url));
	if(name == "")
		name = "download";
	(stem, ext) := splitext(name);
	path := dir + "/" + name;
	for(i := 1; ; i++) {
		(ok, nil) := sys->stat(path);
		if(ok < 0)
			break;
		path = sys->sprint("%s/%s-%d%s", dir, stem, i, ext);
	}
	fd := sys->create(path, Sys->OWRITE|Sys->OEXCL, 8r644);
	if(fd == nil)
		return (nil, big 0, sys->sprint("cannot create %s: %r", path));
	size := big 0;
	buf := array[Sys->ATOMICIO] of byte;
	while((n := sys->read(bfd, buf, len buf)) > 0) {
		if(sys->write(fd, buf, n) != n) {
			e := sys->sprint("writing %s: %r", path);
			sys->remove(path);
			return (nil, big 0, e);
		}
		size += big n;
	}
	if(n < 0) {
		e := sys->sprint("reading %s: %r", url);
		sys->remove(path);
		return (nil, big 0, e);
	}
	return (path, size, nil);
}

# whether a response is to be saved and not shown (RFC 6266 4.2: any
# disposition but inline).  A site that serves what its users sent it
# says so of it, and it is not to be a page of that site's.
attachment(header: string): int
{
	(nil, lines) := sys->tokenize(header, "\r\n");
	for(; lines != nil; lines = tl lines) {
		l := hd lines;
		if(!prefix(lower(l), "content-disposition:"))
			continue;
		t := l[len "content-disposition:":];
		for(i := 0; i < len t && t[i] != ';'; i++)
			;
		t = lower(squash(t[0:i]));
		if(t != "" && t != "inline" && (sys->tokenize(t + ".", "=")).t0 == 1)	# (one that is only a name says nothing of it)
			return 1;
	}
	return 0;
}

# Content-Disposition's filename, if the header has one
dispositionname(header: string): string
{
	(nil, lines) := sys->tokenize(header, "\r\n");
	for(; lines != nil; lines = tl lines) {
		l := hd lines;
		if(!prefix(lower(l), "content-disposition:"))
			continue;
		(nil, parts) := sys->tokenize(l[len "content-disposition:":], ";");
		for(; parts != nil; parts = tl parts) {
			p := squash(hd parts);
			if(prefix(lower(p), "filename=")) {
				v := p[len "filename=":];
				if(len v >= 2 && v[0] == '"' && v[len v - 1] == '"')
					v = v[1:len v - 1];
				return v;
			}
		}
	}
	return nil;
}

# the last element of a URL's path
urlname(url: string): string
{
	for(i := 0; i < len url; i++)
		if(url[i] == '?' || url[i] == '#') {
			url = url[0:i];
			break;
		}
	for(i = len url - 1; i >= 0; i--)
		if(url[i] == '/')
			return url[i+1:];
	return nil;
}

# a name with only letters, digits, '.', '-' and '_' (others '_'), not
# starting with '.', and not over 120 characters; the plumber's rules
# take a file's name as such characters
safename(s: string): string
{
	r := "";
	for(i := 0; i < len s && len r < 120; i++) {
		c := s[i];
		if(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '.' || c == '-' || c == '_')
			r[len r] = c;
		else
			r[len r] = '_';
	}
	while(len r > 0 && r[0] == '.')
		r = r[1:];
	return r;
}

splitext(name: string): (string, string)
{
	for(i := len name - 1; i > 0; i--)
		if(name[i] == '.')
			return (name[0:i], name[i:]);
	return (name, "");
}

# what is saved is opened: plumbed, as a file name, to whatever opens
# files (Xenith, Lucifer's presentation); nothing if there is no plumber
plumbfile(path: string)
{
	if(plumbmsg == nil && (plumbmsg = load Plumbmsg Plumbmsg->PATH) == nil)
		return;
	if(plumbmsg->init(1, nil, 0) < 0)
		return;
	dir := "/";
	for(i := len path - 1; i > 0; i--)
		if(path[i] == '/') {
			dir = path[0:i];
			break;
		}
	m := ref Msg("charon", nil, dir, "text", nil, array of byte path);
	m.send();
}

openedpage(url, ctype, path: string, size: big): array of byte
{
	return array of byte ("<!doctype html><title>" + escape(basename(path)) + "</title>" +
		"<body style='font-family: sans-serif; margin: 2em 3em; color: #333'>" +
		"<h1 style='font-size: 1.4em; font-weight: normal'>Not shown here</h1>" +
		"<p style='overflow-wrap: anywhere'>" + escape(path) + "</p>" +
		"<p style='color: #555'>" + escape(ctype) + ", " + string size + " bytes: sent to the plumber</p>" +
		"<p style='overflow-wrap: anywhere; color: #555'>" + escape(url) + "</p>");
}

savedpage(url, ctype, path: string, size: big): array of byte
{
	return array of byte ("<!doctype html><title>Saved " + escape(basename(path)) + "</title>" +
		"<body style='font-family: sans-serif; margin: 2em 3em; color: #333'>" +
		"<h1 style='font-size: 1.4em; font-weight: normal'>Saved</h1>" +
		"<p style='overflow-wrap: anywhere'>" + escape(path) + "</p>" +
		"<p style='color: #555'>" + escape(ctype) + ", " + string size + " bytes, from</p>" +
		"<p style='overflow-wrap: anywhere; color: #555'>" + escape(url) + "</p>");
}

basename(path: string): string
{
	for(i := len path - 1; i >= 0; i--)
		if(path[i] == '/')
			return path[i+1:];
	return path;
}

readstr(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	return squash(string readall(fd));
}

# ---- small things ----

param(ctype, name: string): string
{
	(nil, l) := sys->tokenize(ctype, ";");
	for(; l != nil; l = tl l) {
		s := squash(hd l);
		if(prefix(lower(s), name + "=")) {
			v := s[len name + 1:];
			if(len v >= 2 && v[0] == '"')
				v = v[1:len v - 1];
			return v;
		}
	}
	return nil;
}

# the bytes of a text/plain page wrapped in a <pre>, with the two
# characters that would be markup escaped (in any ASCII-compatible
# charset; UTF-16 pages are not expected as plain text)
escapebytes(data: array of byte): array of byte
{
	n := 0;
	for(i := 0; i < len data; i++)
		if(data[i] == byte '<')
			n += 4;
		else if(data[i] == byte '&')
			n += 5;
		else
			n++;
	pre := array of byte "<pre>";
	post := array of byte "</pre>";
	r := array[len pre + n + len post] of byte;
	r[0:] = pre;
	k := len pre;
	for(i = 0; i < len data; i++)
		case int data[i] {
		'<' =>
			r[k:] = array of byte "&lt;";
			k += 4;
		'&' =>
			r[k:] = array of byte "&amp;";
			k += 5;
		* =>
			r[k++] = data[i];
		}
	r[k:] = post;
	return r;
}

escape(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'<' => r += "&lt;";
		'&' => r += "&amp;";
		* => r[len r] = s[i];
		}
	return r;
}

squash(s: string): string
{
	r := "";
	sp := 1;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == ' ' || c == '\t' || c == '\n' || c == '\r') {
			if(!sp)
				r[len r] = ' ';
			sp = 1;
		} else {
			r[len r] = c;
			sp = 0;
		}
	}
	if(len r > 0 && r[len r - 1] == ' ')
		r = r[0:len r - 1];
	return r;
}

# the media type of a Content-Type, without its parameters
mediatype(ct: string): string
{
	e := len ct;
	for(i := 0; i < len ct; i++)
		if(ct[i] == ';') {
			e = i;
			break;
		}
	st := 0;
	while(st < e && (ct[st] == ' ' || ct[st] == '\t'))
		st++;
	while(e > st && (ct[e-1] == ' ' || ct[e-1] == '\t'))
		e--;
	return ct[st:e];
}

lower(s: string): string
{
	r := s;
	for(i := 0; i < len r; i++)
		if(r[i] >= 'A' && r[i] <= 'Z')
			r[i] += 'a' - 'A';
	return r;
}

trim(s: string): string
{
	for(i := 0; i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'); i++)
		;
	for(j := len s; j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'); j--)
		;
	return s[i:j];
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

suffix(s, t: string): int
{
	return len s >= len t && s[len s - len t:] == t;
}

index(s, t: string): int
{
	for(i := 0; i+len t <= len s; i++)
		if(s[i:i+len t] == t)
			return i;
	return -1;
}

layoutmod(): Layout
{
	return layout;
}

# ---- the display's pixels (page.m) ----

pxscale := 1.0;

scale(r: real)
{
	if(r < 0.25)
		r = 0.25;
	if(r > 4.0)
		r = 4.0;
	pxscale = r;
}

dpr(): real
{
	return pxscale;
}

# n CSS px (an image's natural size) in device pixels
dpx(n: int, st: ref Style->St): int
{
	return int (real n * pxscale * st.zoom);
}

# the device pixels to an svg element's own unit, whose styles are zoomed
zdpr(st: ref Style->St): real
{
	if(st == nil)
		return pxscale;
	return pxscale * st.zoom;
}

# ---- settings (page.m) ----

Setting: adt {
	name:	string;
	values:	array of string;	# the first is the default
	cur:	string;
};

settab: array of ref Setting;
setvers := -1;		# the settings file's qid.vers when read; -2 none
setmtime := 0;

settings0()
{
	if(settab != nil)
		return;
	settab = array[] of {
		ref Setting("images", array[] of {"on", "click"}, "on"),
		ref Setting("fonts", array[] of {"web", "system"}, "web"),
		ref Setting("effects", array[] of {"on", "off"}, "on"),
		ref Setting("scripts", array[] of {"on", "off"}, "off"),
		ref Setting("framescripts", array[] of {"on", "same", "off"}, "same"),
		ref Setting("scrollbars", array[] of {"on", "off"}, "on"),
	};
}

setting(name: string): string
{
	settings0();
	for(i := 0; i < len settab; i++)
		if(settab[i].name == name)
			return settab[i].cur;
	return nil;
}

set(line: string): string
{
	settings0();
	(n, l) := sys->tokenize(line, " \t\n");
	if(n != 2)
		return "usage: name value";
	name := hd l;
	v := hd tl l;
	for(i := 0; i < len settab; i++) {
		t := settab[i];
		if(t.name != name)
			continue;
		for(j := 0; j < len t.values; j++)
			if(t.values[j] == v) {
				t.cur = v;
				if(name == "effects")
					layout->seteffects(v == "on");
				return nil;
			}
		vs := t.values[0];
		for(j = 1; j < len t.values; j++)
			vs += " | " + t.values[j];
		return name + ": " + vs;
	}
	return "no setting " + name;
}

settings(): string
{
	settings0();
	s := "";
	for(i := 0; i < len settab; i++)
		s += settab[i].name + " " + settab[i].cur + "\n";
	return s;
}

settingsfile(): string
{
	(d, nil, err) := readfile("/dev/user");
	if(err != nil || len d == 0)
		return nil;
	return "/usr/" + string d + "/" + SETTINGS;
}

# the file, if it has changed since it was read; a line it gets wrong is
# passed over, leaving that setting as it was
readsettings()
{
	settings0();
	f := settingsfile();
	if(f == nil)
		return;
	(ok, dir) := sys->stat(f);
	if(ok < 0) {
		setvers = -2;
		return;
	}
	if(dir.qid.vers == setvers && dir.mtime == setmtime)
		return;
	setvers = dir.qid.vers;
	setmtime = dir.mtime;
	(d, nil, err) := readfile(f);
	if(err != nil)
		return;
	(nil, lines) := sys->tokenize(string d, "\n");
	for(; lines != nil; lines = tl lines)
		if(len hd lines > 0 && (hd lines)[0] != '#')
			set(hd lines);
}

save(): string
{
	f := settingsfile();
	if(f == nil)
		return "who is the user?";
	# /usr/<user>/lib/charon
	for(i := len "/usr/"; i < len f; i++)
		if(f[i] == '/' && i > len "/usr/")
			if(sys->stat(f[0:i]).t0 < 0 && sys->create(f[0:i], Sys->OREAD, Sys->DMDIR|8r775) == nil)
				return sys->sprint("cannot make %s: %r", f[0:i]);
	fd := sys->create(f, Sys->OWRITE, 8r664);
	if(fd == nil)
		return sys->sprint("cannot write %s: %r", f);
	b := array of byte settings();
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("cannot write %s: %r", f);
	fd = nil;
	(ok, dir) := sys->stat(f);
	if(ok >= 0) {
		setvers = dir.qid.vers;
		setmtime = dir.mtime;
	}
	return nil;
}
