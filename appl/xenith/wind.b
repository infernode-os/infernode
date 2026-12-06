implement Windowm;

include "common.m";

sys : Sys;
utils : Utils;
drawm : Draw;
graph : Graph;
gui : Gui;
dat : Dat;
bufferm : Bufferm;
textm : Textm;
filem : Filem;
look : Look;
scrl : Scroll;
xenith : Xenith;
docview : Docview;
asyncio : Asyncio;

include "keyboard.m";

framem : Framem;

sprint : import sys;
FALSE, TRUE, XXX, Astring : import Dat;
Reffont, reffont, Lock, Ref, button, modbutton, mouse, casync : import dat;
Point, Rect, Image, Display, Font, Chans : import drawm;
min, max, error, warning, stralloc, strfree : import utils;
font, draw : import graph;
black, white, mainwin, display : import gui;
Buffer : import bufferm;
Body, Text, Tag : import textm;
File : import filem;
Xfid : import Xfidm;
scrdraw : import scrl;
tagcols, textcols : import xenith;
BACK, HIGH, BORD, TEXT, HTEXT, NCOL : import Framem;
AsyncMsg : import asyncio;

init(mods : ref Dat->Mods)
{
	sys = mods.sys;
	dat = mods.dat;
	utils = mods.utils;
	drawm = mods.draw;
	graph = mods.graph;
	gui = mods.gui;
	textm = mods.textm;
	filem = mods.filem;
	bufferm = mods.bufferm;
	look = mods.look;
	scrl = mods.scroll;
	xenith = mods.xenith;
	framem = mods.framem;

	# Get async I/O module from mods (already initialized by xenith.b)
	asyncio = mods.asyncio;
	docview = mods.docview;
}

winid : int;
nullwin : Window;

Window.init(w : self ref Window, clone : ref Window, r : Rect)
{
	r1, br : Rect;
	f : ref File;
	rf : ref Reffont;
	rp : ref Astring;
	nc : int;
	dummy : ref File = nil;

	c := w.col;
	*w = nullwin;
	w.col = c;
	w.nopen = array[Dat->QMAX] of byte;
	for (i := 0; i < Dat->QMAX; i++)
		w.nopen[i] = byte 0;
	w.qlock = Lock.init();
	w.ctllock = Lock.init();
	w.refx = Ref.init();
	w.tag = textm->newtext();
	w.tag.w = w;
	w.taglines = 1;
	w.tagexpand = TRUE;
	w.tagsafe = FALSE;
	w.body = textm->newtext();
	w.body.w = w;
	w.id = ++winid;
	w.refx.inc();
	if(dat->globalincref)
		w.refx.inc();
	w.ctlfid = ~0;
	w.utflastqid = -1;
	r1 = r;
	
	w.tagtop = r;
	w.tagtop.max.y = r.min.y + font.height;
	
	r1.max.y = r1.min.y + font.height;
	reffont.r.inc();
	f = dummy.addtext(w.tag);
	w.tag.init(f, r1, reffont, tagcols);
	w.tag.what = Tag;
	# tag is a copy of the contents, not a tracked image 
	if(clone != nil){
		w.tag.delete(0, w.tag.file.buf.nc, TRUE);
		nc = clone.tag.file.buf.nc;
		rp = utils->stralloc(nc);
		clone.tag.file.buf.read(0, rp, 0, nc);
		w.tag.insert(0, rp.s, nc, TRUE, 0);
		utils->strfree(rp);
		rp = nil;
		w.tag.file.reset();
		w.tag.setselect(nc, nc);
	}
	r1 = r;
	r1.min.y += w.taglines*font.height + 1;
	if(r1.max.y < r1.min.y)
		r1.max.y = r1.min.y;
	f = nil;
	if(clone != nil){
		f = clone.body.file;
		w.body.org = clone.body.org;
		w.isscratch = clone.isscratch;
		rf = Reffont.get(FALSE, FALSE, FALSE, clone.body.reffont.f.name);
	}else
		rf = Reffont.get(FALSE, FALSE, FALSE, nil);
	f = f.addtext(w.body);
	w.body.what = Body;
	# before init, which fills the frame
	w.body.frame.wrapword = dat->globalwrapword;
	if(clone != nil)
		w.body.frame.wrapword = clone.body.frame.wrapword;
	w.body.init(f, r1, rf, textcols);
	r1.min.y -= 1;
	r1.max.y = r1.min.y+1;
	draw(mainwin, r1, tagcols[BORD], nil, (0, 0));
	scrdraw(w.body);
	w.r = r;
	w.r.max.y = w.body.frame.r.max.y;
	br.min = w.tag.scrollr.min;
	br.max.x = br.min.x + button.r.dx();
	br.max.y = br.min.y + button.r.dy();
	draw(mainwin, br, button, nil, button.r.min);
	w.filemenu = TRUE;
	w.maxlines = w.body.frame.maxlines;
	w.autoindent = dat->globalautoindent;
	if(clone != nil){
		w.dirty = clone.dirty;
		w.autoindent = clone.autoindent;
		w.body.setselect(clone.body.q0, clone.body.q1);
		w.settag();
	}
}

taglines(w: ref Window, r: Rect): int
{
	if(!w.tagexpand)
		return 1;
	w.tag.frame.noredraw = 1;
	w.tag.reshape(r, TRUE);
	w.tag.frame.noredraw = 0;

	if(w.tag.frame.nlines >= w.tag.frame.maxlines)
		return w.tag.frame.maxlines;
	rune := ref Astring;
	n := w.tag.frame.nlines;
	if(w.tag.file.buf.nc == 0)
		return 1;
	w.tag.file.buf.read(w.tag.file.buf.nc - 1, rune, 0, 1);
	if(rune.s[0] == '\n')
		n++;
	if(n == 0)
		n = 1;
	return n;
}

# Wrap the body's lines by word (Wrap word) or anywhere (Wrap char),
# and lay it out again. Only the display changes: lines are still
# what newlines end, to addresses and to the files.
Window.setwrap(w : self ref Window, word : int)
{
	word = word != 0;
	if(w.body.frame.wrapword == word)
		return;
	w.body.frame.wrapword = word;
	if(w.body.frame.b != nil && w.col != nil)
		w.reshape(w.r, FALSE, TRUE);
}

Window.reshape(w : self ref Window, r : Rect, safe : int, keepextra: int) : int
{
	r1, br : Rect;
	y, oy : int;
	tagresized, mouseintag : int;
	b : ref Image;
	p : Point;

	w.tagtop = r;
	w.tagtop.max.y = r.min.y+font.height;
	
# TAG If necessary, recompute the number of lines that should
# be in the tag;

	r1 = r;
	r1.max.y = min(r.max.y, r1.min.y + w.taglines*font.height);
	y = r1.max.y;
	mouseintag = mouse.xy.in(w.tag.all);
	if(!safe || !w.tagsafe || ! w.tag.all.eq(r1)){
		w.taglines = taglines(w, r);
		w.tagsafe = TRUE;
	}
# END TAG

	r1 = r;
	r1.max.y = min(r.max.y, r1.min.y + w.taglines*font.height);
	y = r1.max.y;
	tagresized = 0;
	if(1|| !safe || !w.tag.frame.r.eq(r1)){
		tagresized = 1;
		w.tag.reshape(r1, TRUE);
		y = w.tag.frame.r.max.y;
		b = button;
		if(w.body.file.mod && !w.isdir && !w.isscratch)
			b = modbutton;
		br.min = w.tag.scrollr.min;
		br.max.x = br.min.x + b.r.dx();
		br.max.y = br.min.y + b.r.dy();
		draw(mainwin, br, b, nil, b.r.min);
# TAG
		if(mouseintag && !mouse.xy.in(w.tag.all)){
			p = mouse.xy;
			p.y = w.tag.all.max.y-3;
			graph->cursorset(p);
		}
# END TAG
	}
	
	r1 = r;
	r1.min.y = y;
	if(tagresized || !safe || !w.body.frame.r.eq(r1)){
		oy = y;
		if(y+1+w.body.frame.font.height <= r.max.y ){ # no body was > r.max.y
			r1.min.y = y;
			r1.max.y = y + 1;
			draw(mainwin, r1, tagcols[BORD], nil, (0, 0));
			y++;
			r1.min.y = min(y, r.max.y);
			r1.max.y = r.max.y;
		}else{
			r1.min.y = y;
			r1.max.y = y;
		}
		w.r = r;
		w.r.max.y = w.body.reshape(r1, keepextra);
		scrdraw(w.body);
		w.body.all.min.y = oy;
	}
	w.maxlines = min(w.body.frame.nlines, max(w.maxlines, w.body.frame.maxlines));

	# a document shown is drawn again for the window's new size
	if(docview->shown(w))
		docview->draw(w);

	return w.r.max.y;
}

Window.lock1(w : self ref Window, owner : int)
{
	w.refx.inc();
	w.qlock.lock();
	w.owner = owner;
}

Window.lock(w : self ref Window, owner : int)
{
	i : int;
	f : ref File;

	f = w.body.file;
	for(i=0; i<f.ntext; i++)
		f.text[i].w.lock1(owner);
}

Window.unlock(w : self ref Window)
{
	f : ref File;
	# subtle: loop runs backwards to avoid tripping over
	# winclose indirectly editing f.text and freeing f
	# on the last iteration of the loop

	f = w.body.file;
	for(i:=f.ntext-1; i>=0; i--){
		w = f.text[i].w;
		w.owner = 0;
		w.qlock.unlock();
		w.close();
	}
}

Window.mousebut(w : self ref Window)
{
	graph->cursorset(w.tag.scrollr.min.add(w.tag.scrollr.max).div(2));
}

Window.dirfree(w : self ref Window)
{
	i : int;
	dl : ref Dat->Dirlist;

	if(w.isdir){
		for(i=0; i<w.ndl; i++){
			dl = w.dlp[i];
			dl.r = nil;
			dl = nil;
		}
	}
	w.dlp = nil;
	w.ndl = 0;
}

Window.close(w : self ref Window)
{
	i : int;

	if(w.refx.dec() == 0){
		# Cancel any pending async operations
		if(w.asyncload != nil) {
			asyncio->asynccancel(w.asyncload);
			w.asyncload = nil;
		}
		if(w.asyncsave != nil) {
			asyncio->asynccancel(w.asyncsave);
			w.asyncsave = nil;
		}
		w.dirfree();
		docview->release(w);
		w.tag.close();
		w.body.close();
		if(dat->activewin == w)
			dat->activewin = nil;
		for(i=0; i<w.nincl; i++)
			w.incl[i] = nil;
		w.incl = nil;
		w.events = nil;
		w = nil;
	}
}

Window.delete(w : self ref Window)
{
	x : ref Xfid;

	x = w.eventx;
	if(x != nil){
		w.nevents = 0;
		w.events = nil;
		w.eventx = nil;
		x.c <-= Xfidm->Xnil;
	}
}

Window.undo(w : self ref Window, isundo : int)
{
	body : ref Text;
	i : int;
	f : ref File;
	v : ref Window;

	if(w==nil)
		return;
	w.utflastqid = -1;
	body = w.body;
	(body.q0, body.q1) = body.file.undo(isundo, body.q0, body.q1);
	body.show(body.q0, body.q1);
	f = body.file;
	for(i=0; i<f.ntext; i++){
		v = f.text[i].w;
		v.dirty = (f.seq != v.putseq);
		if(v != w){
			v.body.q0 = v.body.frame.p0+v.body.org;
			v.body.q1 = v.body.frame.p1+v.body.org;
		}
	}
	w.settag();
}

Window.setname(w : self ref Window, name : string, n : int)
{
	t : ref Text;
	v : ref Window;
	i : int;

	t = w.body;
	if(t.file.name == name)
		return;
	w.isscratch = FALSE;
	if(n>=6 && name[n-6:n] == "/guide")
		w.isscratch = TRUE;
	else if(n>=7 && name[n-7:n] == "+Errors")
		w.isscratch = TRUE;
	t.file.setname(name, n);
	for(i=0; i<t.file.ntext; i++){
		v = t.file.text[i].w;
		v.settag();
		v.isscratch = w.isscratch;
	}
}

Window.typex(w : self ref Window, t : ref Text, r : int)
{
	i : int;

	t.typex(r, w.echomode);
	if(t.what == Body)
		for(i=0; i<t.file.ntext; i++)
			scrdraw(t.file.text[i]);
	w.settag();
}

Window.cleartag(w : self ref Window)
{
	i, n : int;
	r : ref Astring;

	# w must be committed 
	n = w.tag.file.buf.nc;
	r = utils->stralloc(n);
	w.tag.file.buf.read(0, r, 0, n);
	(nil, i) = look->tagname(r.s[0:n]);
	for(; i<n; i++)
		if(r.s[i] == '|')
			break;
	if(i == n)
		return;
	i++;
	w.tag.delete(i, n, TRUE);
	utils->strfree(r);
	r = nil;
	w.tag.file.mod = FALSE;
	if(w.tag.q0 > i)
		w.tag.q0 = i;
	if(w.tag.q1 > i)
		w.tag.q1 = i;
	w.tag.setselect(w.tag.q0, w.tag.q1);
}

Window.settag(w : self ref Window)
{
	i : int;
	f : ref File;

	f = w.body.file;
	for(i=0; i<f.ntext; i++){
		v := f.text[i].w;
		# a Zerox deleted while a client still holds it stays on the
		# file, with no column, until the client lets go
		if(v.col != nil && (v.col.safe || v.body.frame.maxlines>0))
			v.settag1();
	}
}

Window.settag1(w : self ref Window)
{
	ii, j, k, n, bar, dirty : int;
	old : ref Astring;
	new : string;
	r : int;
	b : ref Image;
	q0, q1 : int;
	br : Rect;

	if(w.tag.ncache!=0 || w.tag.file.mod)
		w.commit(w.tag);	# check file name; also can now modify tag
	old = utils->stralloc(w.tag.file.buf.nc);
	w.tag.file.buf.read(0, old, 0, w.tag.file.buf.nc);
	oname : string;
	(oname, ii) = look->tagname(old.s[0:w.tag.file.buf.nc]);
	qname := look->tagquote(w.body.file.name);
	if(oname != w.body.file.name || old.s[0:ii] != qname){
		w.tag.delete(0, ii, TRUE);
		w.tag.insert(0, qname, len qname, TRUE, 0);
		strfree(old);
		old = nil;
		old = utils->stralloc(w.tag.file.buf.nc);
		w.tag.file.buf.read(0, old, 0, w.tag.file.buf.nc);
		ii = len qname;
	}
	# The bar that ends the commands is the first after the name: a
	# name with a bar in it (quoted) had its own taken for it, and all
	# after it kept as the user's text after a new list of commands, at
	# every settag: a tag grew without end, with no input (300K)
	r = -1;
	if((rb := utils->strchr(old.s[ii:w.tag.file.buf.nc], '|')) >= 0)
		r = ii + rb;
	bar0 := r;
	new = qname + " Del Snarf";
	if(w.filemenu){
		if(w.body.file.delta.nc>0 || w.body.ncache)
			new += " Undo";
		if(w.body.file.epsilon.nc > 0)
			new += " Redo";
		dirty = w.body.file.name != nil && (w.body.ncache || w.body.file.seq!=w.putseq);
		if(!w.isdir && dirty)
			new += " Put";
	}
	if(w.isdir)
		new += " Get";
	l := len w.body.file.name;
	if(l >= 2 && w.body.file.name[l-2: ] == ".b")
		new += " Limbo";
	new += docview->commands(w);
	new += " |";
	r = bar0;
	if(r >= 0)
		k = r+1;
	else{
		k = w.tag.file.buf.nc;
		if(w.body.file.seq == 0)
			new += " Look ";
	}
	resize := 0;
	if(new != old.s[0:k]){
		resize = 1;
		n = k;
		if(n > len new)
			n = len new;
		for(j=0; j<n; j++)
			if(old.s[j] != new[j])
				break;
		q0 = w.tag.q0;
		q1 = w.tag.q1;
		w.tag.delete(j, k, TRUE);
		w.tag.insert(j, new[j:], len new - j, TRUE, 0);
		# try to preserve user selection 
		r = bar0;
		if(r >= 0){
			bar = r;
			if(q0 > bar){
				bar = (len qname + utils->strchr(new[len qname:], '|'))-bar;
				w.tag.q0 = q0+bar;
				w.tag.q1 = q1+bar;
			}
		}
	}
	strfree(old);
	old = nil;
	new = nil;
	w.tag.file.mod = FALSE;
	n = w.tag.file.buf.nc+w.tag.ncache;
	if(w.tag.q0 > n)
		w.tag.q0 = n;
	if(w.tag.q1 > n)
		w.tag.q1 = n;
	w.tag.setselect(w.tag.q0, w.tag.q1);
	b = button;
	if(!w.isdir && !w.isscratch && (w.body.file.mod || w.body.ncache))
		b = modbutton;
	br.min = w.tag.scrollr.min;
	br.max.x = br.min.x + b.r.dx();
	br.max.y = br.min.y + b.r.dy();
	draw(mainwin, br, b, nil, b.r.min);
#	if(resize){
#		w.tagsafe = 0;
#		w.reshape(w.r, TRUE, TRUE);
#	}
}

Window.commit(w : self ref Window, t : ref Text)
{
	r : ref Astring;
	i : int;
	f : ref File;

	t.commit(TRUE);
	f = t.file;
	if(f.ntext > 1)
		for(i=0; i<f.ntext; i++)
			f.text[i].commit(FALSE);	# no-op for t 
	if(t.what == Body)
		return;
	r = utils->stralloc(w.tag.file.buf.nc);
	w.tag.file.buf.read(0, r, 0, w.tag.file.buf.nc);
	name : string;
	(name, i) = look->tagname(r.s[0:w.tag.file.buf.nc]);
	if(name != w.body.file.name){
		dat->seq++;
		w.body.file.mark();
		w.body.file.mod = TRUE;
		w.dirty = TRUE;
		w.setname(name, len name);
		w.settag();
	}
	utils->strfree(r);
	r = nil;
}

Window.addincl(w : self ref Window, r : string, n : int)
{
	{
		(ok, d) := sys->stat(r);
		if(ok < 0){
			if(r[0] == '/')
				raise "e";
			(r, n) = look->dirname(w.body, r, n);
			(ok, d) = sys->stat(r);
			if(ok < 0)
				raise "e";
		}
		if((d.mode&Sys->DMDIR) == 0){
			warning(nil, sprint("%s: not a directory\n", r));
			r = nil;
			return;
		}
		w.nincl++;
		owi := w.incl;
		w.incl = array[w.nincl] of string;
		w.incl[1:] = owi[0:w.nincl-1];
		owi = nil;
		w.incl[0] = r;
		r = nil;
	}
	exception{
		* =>
			warning(nil, sprint("%s: %r\n", r));
			r = nil;
	}
}

Window.clean(w : self ref Window, conservative : int, exiting : int) : int	# as it stands, conservative is always TRUE 
{
	if(w.isscratch || w.isdir)	# don't whine if it's a guide file, error window, etc. 
		return TRUE;
	if((!conservative||exiting) && w.nopen[Dat->QWevent]>byte 0)
		return TRUE;
	if(w.dirty){
		if(w.body.file.name != nil)
			warning(nil, sprint("%s modified\n", w.body.file.name));
		else{
			if(w.body.file.buf.nc < 100)	# don't whine if it's too small 
				return TRUE;
			warning(nil, "unnamed file modified\n");
		}
		w.dirty = FALSE;
		return FALSE;
	}
	return TRUE;
}

Window.ctlprint(w : self ref Window, fonts : int) : string
{
	s := sprint("%11d %11d %11d %11d %11d ", w.id, w.tag.file.buf.nc,
			w.body.file.buf.nc, w.isdir, w.dirty);
	if(fonts){
		# Acme's eight fields, then how the body wraps (Wrap)
		wrap := "char";
		if(w.body.frame.wrapword)
			wrap = "word";
		return sprint("%s%11d %q %11d %s ", s, w.body.frame.r.dx(), w.body.reffont.f.name,
			w.body.frame.maxtab, wrap);
	}
	return s;
}

Window.event(w : self ref Window, fmt : string)
{
	n : int;
	x : ref Xfid;

	if(w.nopen[Dat->QWevent] == byte 0)
		return;
	# changed by none of the window's own (mouse, keys, a client): told
	# as Xenith's, where it once exited, every unsaved window lost
	if(w.owner == 0)
		w.owner = 'F';
	n = len fmt;
	w.events[len w.events] = w.owner;
	w.events += fmt;
	w.nevents += n+1;
	x = w.eventx;
	if(x != nil){
		w.eventx = nil;
		x.c <-= Xfidm->Xnil;
	}
}

# Parse a hex color string like "#1E1E2E" into RGB values
# Returns (r, g, b, ok) where ok=1 on success, 0 on failure
parsehexrgb(s: string): (int, int, int, int)
{
	if(len s == 0)
		return (0, 0, 0, 0);
	if(s[0] == '#')
		s = s[1:];
	if(len s != 6)
		return (0, 0, 0, 0);

	r, g, b: int;
	for(i := 0; i < 6; i++){
		c := s[i];
		if(c >= '0' && c <= '9')
			c -= '0';
		else if(c >= 'a' && c <= 'f')
			c = c - 'a' + 10;
		else if(c >= 'A' && c <= 'F')
			c = c - 'A' + 10;
		else
			return (0, 0, 0, 0);
		case i {
		0 => r = int c << 4;
		1 => r |= int c;
		2 => g = int c << 4;
		3 => g |= int c;
		4 => b = int c << 4;
		5 => b |= int c;
		}
	}
	return (r, g, b, 1);
}

# Parse a hex color string into an Image
parsehexcolor(s: string): ref Image
{
	(r, g, b, ok) := parsehexrgb(s);
	if(ok == 0)
		return nil;
	return display.rgb(r, g, b);
}

# Return contrasting text color (black or white) for given background RGB
contrastingtext(r, g, b: int): ref Image
{
	# Luminance formula: (0.299*R + 0.587*G + 0.114*B)
	# Scaled to avoid floats, threshold at 128*1000 = 128000
	lum := 299*r + 587*g + 114*b;
	if(lum > 128000)
		return black;
	return white;
}

# Parse a line like "tagbg #1E1E2E" and return (key, color, rawvalue)
parsecolorline(line: string): (string, ref Image, string)
{
	# Skip leading whitespace
	i := 0;
	while(i < len line && (line[i] == ' ' || line[i] == '\t'))
		i++;
	if(i >= len line)
		return (nil, nil, nil);

	# Find end of key
	j := i;
	while(j < len line && line[j] != ' ' && line[j] != '\t')
		j++;
	if(j >= len line)
		return (nil, nil, nil);

	key := line[i:j];

	# Skip whitespace between key and value
	i = j;
	while(i < len line && (line[i] == ' ' || line[i] == '\t'))
		i++;
	if(i >= len line)
		return (nil, nil, nil);

	# Find end of value (stop at newline or end)
	j = i;
	while(j < len line && line[j] != '\n' && line[j] != ' ' && line[j] != '\t')
		j++;

	value := line[i:j];
	col := parsehexcolor(value);

	return (key, col, value);
}

# Apply color overrides from colorstr to a window
Window.applycolors(w: self ref Window)
{
	tc := array[NCOL] of ref Image;
	bc := array[NCOL] of ref Image;

	# Start with global defaults
	for(i := 0; i < NCOL; i++){
		tc[i] = tagcols[i];
		bc[i] = textcols[i];
	}

	# Track what was explicitly set and store RGB for auto-contrast
	tagbg_set := 0;
	tagfg_set := 0;
	bodybg_set := 0;
	bodyfg_set := 0;
	tagbg_r, tagbg_g, tagbg_b: int;
	bodybg_r, bodybg_g, bodybg_b: int;

	# If we have overrides, parse and apply them
	if(w.colorstr != nil){
		s := w.colorstr;
		i := 0;
		while(i < len s){
			# Find end of line
			j := i;
			while(j < len s && s[j] != '\n')
				j++;

			line := s[i:j];
			(key, col, rawval) := parsecolorline(line);

			if(col != nil){
				case key {
				"tagbg" =>
					tc[BACK] = col;
					(tagbg_r, tagbg_g, tagbg_b, tagbg_set) = parsehexrgb(rawval);
				"tagfg" =>
					tc[TEXT] = col;
					tc[HTEXT] = col;
					tagfg_set = 1;
				"taghbg" =>  tc[HIGH] = col;
				"taghfg" =>  tc[HTEXT] = col;
				"tagbord" => tc[BORD] = col;
				"bodybg" =>
					bc[BACK] = col;
					(bodybg_r, bodybg_g, bodybg_b, bodybg_set) = parsehexrgb(rawval);
				"bodyfg" =>
					bc[TEXT] = col;
					bc[HTEXT] = col;
					bodyfg_set = 1;
				"bodyhbg" => bc[HIGH] = col;
				"bodyhfg" => bc[HTEXT] = col;
				"bord" =>    bc[BORD] = col; tc[BORD] = col;
				}
			}

			# Move to next line
			i = j + 1;
		}

		# Auto-apply contrasting text if background set but foreground wasn't
		if(tagbg_set && tagfg_set == 0){
			contrast := contrastingtext(tagbg_r, tagbg_g, tagbg_b);
			tc[TEXT] = contrast;
			tc[HTEXT] = contrast;
		}
		if(bodybg_set && bodyfg_set == 0){
			contrast := contrastingtext(bodybg_r, bodybg_g, bodybg_b);
			bc[TEXT] = contrast;
			bc[HTEXT] = contrast;
		}
	}

	# Apply to tag frame
	for(i = 0; i < NCOL; i++)
		w.tag.frame.cols[i] = tc[i];

	# Apply to body frame
	for(i = 0; i < NCOL; i++)
		w.body.frame.cols[i] = bc[i];

	# Redraw the window
	w.tag.redraw(w.tag.frame.r, w.tag.frame.font, mainwin, -1);
	w.body.redraw(w.body.frame.r, w.body.frame.font, mainwin, -1);
	# Invalidate scrollbar cache to force redraw with new colors
	w.body.lastsr = dat->nullrect;
	scrdraw(w.body);

	# Redraw the button (normal or modified indicator)
	b := button;
	if(!w.isdir && !w.isscratch && (w.body.file.mod || w.body.ncache))
		b = modbutton;
	br := Rect(w.tag.scrollr.min, (w.tag.scrollr.min.x + b.r.dx(), w.tag.scrollr.min.y + b.r.dy()));
	if(w.tag.frame.maxlines > 0)	# not hidden under a window filling its column
		draw(mainwin, br, b, nil, b.r.min);
}

