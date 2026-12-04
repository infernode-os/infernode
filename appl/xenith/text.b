implement Textm;

include "common.m";
include "keyboard.m";
include "complete.m";

sys : Sys;
utils : Utils;
framem : Framem;
drawm : Draw;
xenith : Xenith;
graph : Graph;
gui : Gui;
dat : Dat;
scrl : Scroll;
bufferm : Bufferm;
filem : Filem;
columnm : Columnm;
windowm : Windowm;
exec : Exec;
lookx : Look;
complete: Complete;
asyncio: Asyncio;
docview : Docview;

Dir, sprint : import sys;
dirname : import lookx;
frgetmouse : import xenith;
min, warning, error, stralloc, strfree, isalnum : import utils;
Frame, frinsert, frdelete, frptofchar, frcharofpt, frselect, frdrawsel, frdrawsel0, frtick : import framem;
BUFSIZE, Astring, SZINT, TRUE, FALSE, XXX, Reffont, Dirlist,Scrollwid, Scrollgap, seq, mouse : import dat;
EM_NORMAL, EM_RAW, EM_MASK : import dat;
ALPHA_LATIN, ALPHA_GREEK, ALPHA_CYRILLIC: import Dat;
BACK, TEXT, HIGH, HTEXT : import Framem;
Flushon, Flushoff : import Draw;
Point, Display, Rect, Image : import drawm;
charwidth, bflush, draw : import graph;
black, white, mainwin, display : import gui;
Buffer : import bufferm;
File : import filem;
Column : import columnm;
Window : import windowm;
scrdraw : import scrl;

cvlist: adt {
	ld: int;
	nm: string;
	si: string;
	so: string;
};

#	"@@",  "'EKSTYZekstyz   ",	"ьЕКСТЫЗекстызъЁё",

latintab := array[] of {
	cvlist(
		ALPHA_LATIN,
		"latin",
		nil,
		nil
	),
	cvlist(
		ALPHA_GREEK,
		"greek",
		"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz",
		"ΑΒΞΔΕΦΓΘΙΪΚΛΜΝΟΠΨΡΣΤΥΫΩΧΗΖαβξδεφγθιϊκλμνοπψρστυϋωχηζ"
	),
	cvlist(
		ALPHA_CYRILLIC,
		"cyrillic",
		"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz",
		"АБЧДЭФГШИЙХЛМНОПЕРЩЦУВЮХЯЖабчдэфгшийхлмноперщцувюхяж"
	),
	cvlist(-1, nil, nil, nil)
};

alphabet := ALPHA_LATIN;	# per window perhaps

setalphabet(s: string)
{
	for(a := 0; latintab[a].ld != -1; a++){
		k := latintab[a].ld;
		for(i := 0; latintab[i].ld != -1; i++){
			if(s == transs(latintab[i].nm, k)){
				alphabet = latintab[i].ld;
				return;
			}
		}
	}
}

transc(c: int, k: int): int
{
	for(i := 0; latintab[i].ld != -1; i++){
		if(k == latintab[i].ld){
			si := latintab[i].si;
			so := latintab[i].so;
			ln := len si;
			for(j := 0; j < ln; j++)
				if(c == si[j])
					return so[j];
		}
	}
	return c;
}

transs(s: string, k: int): string
{
	ln := len s;
	for(i := 0; i < ln; i++)
		s[i] = transc(s[i], k);
	return s;
}

init(mods : ref Dat->Mods)
{
	sys = mods.sys;
	framem = mods.framem;
	dat = mods.dat;
	utils = mods.utils;
	drawm = mods.draw;
	xenith = mods.xenith;
	graph = mods.graph;
	gui = mods.gui;
	scrl = mods.scroll;
	bufferm = mods.bufferm;
	filem = mods.filem;
	columnm = mods.columnm;
	windowm = mods.windowm;
	exec = mods.exec;
	lookx = mods.look;
	asyncio = mods.asyncio;
	docview = mods.docview;

	complete = load Complete Complete->PATH;
	if(complete != nil)
		complete->init();
}

TABDIR : con 3;	# width of tabs in directory windows

# remove eventually
KF : con 16rF000;


nulltext : Text;

newtext() : ref Text
{
	t := ref nulltext;
	t.frame = framem->newframe();
	return t;
}

Text.init(t : self ref Text, f : ref File, r : Rect, rf : ref Dat->Reffont, cols : array of ref Image)
{
	t.file = f;
	t.all = r;
	t.scrollr = r;
	t.scrollr.max.x = r.min.x+Scrollwid;
	t.lastsr = dat->nullrect;
	r.min.x += Scrollwid+Scrollgap;
	t.eq0 = ~0;
	t.ncache = 0;
	t.reffont = rf;
	t.tabstop = dat->maxtab;
	for(i:=0; i<Framem->NCOL; i++)
		t.frame.cols[i] = cols[i];
	t.redraw(r, rf.f, mainwin, -1);
}

Text.redraw(t : self ref Text, r : Rect, f : ref Draw->Font, b : ref Image, odx : int)
{
	framem->frinit(t.frame, r, f, b, t.frame.cols);
	rr := t.frame.r;
	rr.min.x -= Scrollwid+Scrollgap;	# back fill to scroll bar
	draw(t.frame.b, rr, t.frame.cols[Framem->BACK], nil, (0, 0));
	# use no wider than 3-space tabs in a directory
	maxt := dat->maxtab;
	if(t.what == Body){
		if(t.w != nil && t.w.isdir)
			maxt = min(TABDIR, dat->maxtab);
		else
			maxt = t.tabstop;
	}
	t.frame.maxtab = maxt*charwidth(f, '0');
	if(t.what==Body && t.w.isdir && odx!=t.all.dx()){
		if(t.frame.maxlines > 0){
			t.reset();
			t.columnate(t.w.dlp,  t.w.ndl);
			t.show(0, 0);
		}
	}else{
		t.fill();
		t.setselect(t.q0, t.q1);
	}
}

Text.reshape(t : self ref Text, r : Rect, keepextra: int) : int
{
	odx : int;
	
	if(r.dy() <= 0)
		r.max.y = r.min.y;
	if(!keepextra)
		r.max.y -= r.dy()%t.frame.font.height;
	odx = t.all.dx();
	t.all = r;
	t.scrollr = r;
	t.scrollr.max.x = r.min.x+Scrollwid;
	t.lastsr = dat->nullrect;
	r.min.x += Scrollwid+Scrollgap;
	framem->frclear(t.frame, 0);
	t.redraw(r, t.frame.font, mainwin, odx);
	if(keepextra && t.frame.r.max.y < t.all.max.y){
		r.min.x -= Scrollgap;
		r.min.y = t.frame.r.max.y;
		r.max.y = t.all.max.y;
		mainwin.draw(r, t.frame.cols[BACK], nil, (0,0));
	}
	return t.all.max.y;
}

Text.close(t : self ref Text)
{
	t.cache = nil;
	framem->frclear(t.frame, 1);
	t.file.deltext(t);
	t.file = nil;
	t.reffont.close();
	if(dat->argtext == t)
		dat->argtext = nil;
	if(dat->typetext == t)
		dat->typetext = nil;
	if(dat->seltext == t)
		dat->seltext = nil;
	if(dat->mousetext == t)
		dat->mousetext = nil;
	if(dat->barttext == t)
		dat->barttext = nil;
}

dircmp(da : ref Dirlist, db : ref Dirlist) : int
{
	if (da.r < db.r)
		return -1;
	if (da.r > db.r)
		return 1;
	return 0;
}

qsort(a : array of ref Dirlist, n : int)
{
	i, j : int;
	t : ref Dirlist;

	while(n > 1) {
		i = n>>1;
		t = a[0]; a[0] = a[i]; a[i] = t;
		i = 0;
		j = n;
		for(;;) {
			do
				i++;
			while(i < n && dircmp(a[i], a[0]) < 0);
			do
				j--;
			while(j > 0 && dircmp(a[j], a[0]) > 0);
			if(j < i)
				break;
			t = a[i]; a[i] = a[j]; a[j] = t;
		}
		t = a[0]; a[0] = a[j]; a[j] = t;
		n = n-j-1;
		if(j >= n) {
			qsort(a, j);
			a = a[j+1:];
		} else {
			qsort(a[j+1:], n);
			n = j;
		}
	}
}

# Finalize directory listing: sort entries and columnate display
# Called from xenith.b when async directory listing completes
dirfinalize(t : ref Text)
{
	if(t == nil || t.w == nil)
		return;

	dlp := t.w.dlp;
	ndl := t.w.ndl;

	if(dlp == nil || ndl == 0)
		return;

	# Calculate widths for each entry
	for(i := 0; i < ndl; i++)
		dlp[i].wid = graph->strwidth(t.frame.font, dlp[i].r);

	# Sort entries
	qsort(dlp, ndl);

	# Columnate and display
	t.columnate(dlp, ndl);
}

Text.columnate(t : self ref Text, dlp : array of ref Dirlist, ndl : int)
{
	i, j, w, colw, mint, maxt, ncol, nrow : int;
	dl : ref Dirlist;
	q1 : int;

	if(t.file.ntext > 1)
		return;
	mint = charwidth(t.frame.font, '0');
	# go for narrower tabs if set more than 3 wide
	t.frame.maxtab = min(dat->maxtab, TABDIR)*mint;
	maxt = t.frame.maxtab;
	colw = 0;
	for(i=0; i<ndl; i++){
		dl = dlp[i];
		w = dl.wid;
		if(maxt-w%maxt<mint || w%maxt==0)
			w += mint;
		if(w % maxt)
			w += maxt-(w%maxt);
		if(w > colw)
			colw = w;
	}
	if(colw == 0)
		ncol = 1;
	else
		ncol = utils->max(1, t.frame.r.dx()/colw);
	nrow = (ndl+ncol-1)/ncol;

	q1 = 0;
	for(i=0; i<nrow; i++){
		for(j=i; j<ndl; j+=nrow){
			dl = dlp[j];
			t.file.insert(q1, dl.r, len dl.r);
			q1 += len dl.r;
			if(j+nrow >= ndl)
				break;
			w = dl.wid;
			if(maxt-w%maxt < mint){
				t.file.insert(q1, "\t", 1);
				q1++;
				w += mint;
			}
			do{
				t.file.insert(q1, "\t", 1);
				q1++;
				w += maxt-(w%maxt);
			}while(w < colw);
		}
		t.file.insert(q1, "\n", 1);
		q1++;
	}
}

Text.loadx(t : self ref Text, q0 : int, file : string, setqid : int) : int
{
	rp : ref Astring;
	i, n : int;
	fd : ref Sys->FD;
	q, q1 : int;
	d : Dir;
	u : ref Text;
	ok : int;

	if(t.ncache!=0 || t.file.buf.nc || t.w==nil || t!=t.w.body || (t.w.isdir && t.file.name==nil))
		error("text.load");

	{
		fd = sys->open(file, Sys->OREAD);
		if(fd == nil){
			warning(nil, sprint("can't open %s: %r\n", file));
			raise "e";
		}
		(ok, d) = sys->fstat(fd);
		if(ok){
			warning(nil, sprint("can't fstat %s: %r\n", file));
			raise "e";
		}
		if(d.qid.qtype & Sys->QTDIR){
			# this is checked in get() but it's possible the file changed underfoot
			if(t.file.ntext > 1){
				warning(nil, sprint("%s is a directory; can't read with multiple windows on it\n", file));
				raise "e";
			}
			t.w.isdir = TRUE;
			t.w.filemenu = FALSE;
			if(t.file.name[len t.file.name-1] != '/')
				t.w.setname(t.file.name + "/", len t.file.name+1);
			# Use async directory listing
			fd = nil;  # Close fd, async will reopen
			if(setqid){
				t.file.dev = d.dev;
				t.file.mtime = d.mtime;
				t.file.qidpath = d.qid.path;
			}
			t.file.unread = 1;  # Mark as still loading
			t.w.dlp = nil;
			t.w.ndl = 0;
			t.w.asyncload = asyncio->asyncloaddir(file, t.w.id);
			return 0;  # Async loading started
		}else{
			tmp : int;

			t.w.isdir = FALSE;
			t.w.filemenu = TRUE;
			# Loaded in the background: a file over 10K, and one whose
			# stat does not say how long it is (a device's file, a
			# server's stream, a pipe), which may never end: a theme's
			# event file answers its next read at the next switch, and
			# read here to its end it froze Xenith for good
			stream := d.length == big 0 || d.dtype == '|';
			if(int d.length > 10*1024 || stream) {
				afd := fd;
				fd = nil;
				if(!stream)
					afd = nil;  # Close fd, async will reopen
				if(setqid){
					t.file.dev = d.dev;
					t.file.mtime = d.mtime;
					t.file.qidpath = d.qid.path;
				}
				t.file.unread = 1;  # Mark as still loading
				if(stream)
					t.w.asyncload = asyncio->asyncloadstream(afd, file, q0, t.w.id);
				else
					t.w.asyncload = asyncio->asyncloadtext(file, q0, t.w.id);
				return 0;  # Async loading started
			}
			tmp = t.file.loadx(q0, fd);
			q1 = q0 + tmp;
		}
		fd = nil;
		if(setqid){
			t.file.dev = d.dev;
			t.file.mtime = d.mtime;
			t.file.qidpath = d.qid.path;
		}
		rp = stralloc(BUFSIZE);
		for(q=q0; q<q1; q+=n){
			n = q1-q;
			if(n > Dat->BUFSIZE)
				n = Dat->BUFSIZE;
			t.file.buf.read(q, rp, 0, n);
			if(q < t.org)
				t.org += n;
			else if(q <= t.org+t.frame.nchars)
				frinsert(t.frame, rp.s, n, q-t.org);
			if(t.frame.lastlinefull)
				break;
		}
		strfree(rp);
		rp = nil;
		for(i=0; i<t.file.ntext; i++){
			u = t.file.text[i];
			if(u != t){
				if(u.org > u.file.buf.nc)	# will be 0 because of reset(), but safety first 
					u.org = 0;
				u.reshape(u.all, TRUE);
				u.backnl(u.org, 0);	# go to beginning of line 
			}
			u.setselect(q0, q0);
		}
		return q1-q0;
	}
	exception{
		* =>
			fd = nil;
			return 0;
	}
	return 0;
}

Text.bsinsert(t : self ref Text, q0 : int, r : string, n : int, tofile : int) : (int, int)
{
	tp : ref Astring;
	bp, up : int;
	i, initial : int;

	{
		if(t.what == Tag)	# can't happen but safety first: mustn't backspace over file name 
			raise "e";
		bp = 0;
		for(i=0; i<n; i++)
			if(r[bp++] == '\b'){
				--bp;
				initial = 0;
				tp = utils->stralloc(n);
				for (k := 0; k < i; k++)
					tp.s[k] = r[k];
				up = i;
				for(; i<n; i++){
					tp.s[up] = r[bp++];
					if(tp.s[up] == '\b')
						if(up == 0)
							initial++;
						else
							--up;
					else
						up++;
				}
				if(initial){
					if(initial > q0)
						initial = q0;
					q0 -= initial;
					t.delete(q0, q0+initial, tofile);
				}
				n = up;
				t.insert(q0, tp.s, n, tofile, 0);
				strfree(tp);
				tp = nil;
				return (q0, n);
			}
		raise "e";
		return(0, 0);
	}
	exception{
		* =>
			t.insert(q0, r, n, tofile, 0);
			return (q0, n);
	}
	return (0, 0);
}

Text.insert(t : self ref Text, q0 : int, r : string, n : int, tofile : int, echomode : int)
{
	c, i : int;
	u : ref Text;

	if(tofile)
		loadrest(t.file);
	if(tofile && t.ncache != 0)
		cachecommit(t);
	if(n == 0)
		return;
	if(t.what == Body && t.w != nil)
		docview->edited(t.w);	# a document of it set again, live
	if(tofile){
		t.file.insert(q0, r, n);
		if(t.what == Body){
			t.w.dirty = TRUE;
			t.w.utflastqid = -1;
		}
		if(t.file.ntext > 1)
			for(i=0; i<t.file.ntext; i++){
				u = t.file.text[i];
				if(u != t){
					u.w.dirty = TRUE;	# always a body 
					u.insert(q0, r, n, FALSE, echomode);
					u.setselect(u.q0, u.q1);
					scrdraw(u);
				}
			}		
	}
	if(q0 < t.q1)
		t.q1 += n;
	if(q0 < t.q0)
		t.q0 += n;
	if(q0 < t.org)
		t.org += n;
	else if(q0 <= t.org+t.frame.nchars) {
		if (echomode == EM_MASK && len r == 1 && r[0] != '\n')
			frinsert(t.frame, "*", n, q0-t.org);
		else
			frinsert(t.frame, r, n, q0-t.org);
	}
	if(t.w != nil){
		c = 'i';
		if(t.what == Body)
			c = 'I';
		if(n <= Dat->EVENTSIZE)
			t.w.event(sprint("%c%d %d 0 %d %s\n", c, q0, q0+n, n, r[0:n]));
		else
			t.w.event(sprint("%c%d %d 0 0 \n", c, q0, q0+n));
	}
}

Text.fill(t : self ref Text)
{
	rp : ref Astring;
	i, n, m, nl : int;

	if(t.frame.lastlinefull || t.nofill)
		return;
	if(t.ncache > 0){
		if(t.w != nil)
			t.w.commit(t);
		else
			t.commit(TRUE);
	}
	rp = stralloc(BUFSIZE);
	do{
		n = t.file.buf.nc-(t.org+t.frame.nchars);
		if(n == 0)
			break;
		if(n > 2000)	# educated guess at reasonable amount 
			n = 2000;
		t.file.buf.read(t.org+t.frame.nchars, rp, 0, n);
		#
		# it's expensive to frinsert more than we need, so
		# count newlines.
		#
		 
		nl = t.frame.maxlines-t.frame.nlines;
		m = 0;
		for(i=0; i<n; ){
			if(rp.s[i++] == '\n'){
				m++;
				if(m >= nl)
					break;
			}
		}
		frinsert(t.frame, rp.s, i, t.frame.nchars);
	}while(t.frame.lastlinefull == FALSE);
	strfree(rp);
	rp = nil;
}

Text.delete(t : self ref Text, q0 : int, q1 : int, tofile : int)
{
	n, p0, p1 : int;
	i, c : int;
	u : ref Text;

	if(tofile)
		loadrest(t.file);
	if(tofile && t.ncache != 0)
		cachecommit(t);
	n = q1-q0;
	if(n == 0)
		return;
	if(t.what == Body && t.w != nil)
		docview->edited(t.w);
	if(tofile){
		t.file.delete(q0, q1);
		if(t.what == Body){
			t.w.dirty = TRUE;
			t.w.utflastqid = -1;
		}
		if(t.file.ntext > 1)
			for(i=0; i<t.file.ntext; i++){
				u = t.file.text[i];
				if(u != t){
					u.w.dirty = TRUE;	# always a body 
					u.delete(q0, q1, FALSE);
					u.setselect(u.q0, u.q1);
					scrdraw(u);
				}
			}
	}
	if(q0 < t.q0)
		t.q0 -= min(n, t.q0-q0);
	if(q0 < t.q1)
		t.q1 -= min(n, t.q1-q0);
	if(q1 <= t.org)
		t.org -= n;
	else if(q0 < t.org+t.frame.nchars){
		p1 = q1 - t.org;
		if(p1 > t.frame.nchars)
			p1 = t.frame.nchars;
		if(q0 < t.org){
			t.org = q0;
			p0 = 0;
		}else
			p0 = q0 - t.org;
		frdelete(t.frame, p0, p1);
		t.fill();
	}
	if(t.w != nil){
		c = 'd';
		if(t.what == Body)
			c = 'D';
		t.w.event(sprint("%c%d %d 0 0 \n", c, q0, q1));
	}
}

Text.constrain(t : self ref Text, q0 : int, q1 : int) : (int, int)
{
	p0 := min(q0, t.file.buf.nc);
	p1 := min(q1, t.file.buf.nc);
	return (p0, p1);
}

onechar : ref Astring;

Text.readc(t : self ref Text, q : int) : int
{
	if(t.cq0<=q && q<t.cq0+t.ncache)
		return t.cache[q-t.cq0];
	# past typing not yet in the file, the file has it ncache sooner:
	# read at q, a scroll's look back from an origin past the typing
	# read past the end of the file (bad assert: Xenith gone)
	if(t.ncache > 0 && q >= t.cq0+t.ncache)
		q -= t.ncache;
	if (onechar == nil)
		onechar = stralloc(1);
	t.file.buf.read(q, onechar, 0, 1);
	return onechar.s[0];
}

# The text from q, n characters of it, typing not yet in the file among
# them, as readc reads one: the file has what follows the typing later.
# Read from the file at q, a scroll up over typing read the wrong text,
# and past the end of the file
Text.readtext(t : self ref Text, q : int, n : int) : string
{
	r := utils->stralloc(BUFSIZE);
	s := "";
	q1 := q+n;
	while(q < q1){
		m := q1-q;
		if(t.ncache > 0 && q >= t.cq0 && q < t.cq0+t.ncache){
			if(m > t.cq0+t.ncache-q)
				m = t.cq0+t.ncache-q;
			s += t.cache[q-t.cq0:q-t.cq0+m];
		}else{
			fq := q;
			if(t.ncache > 0 && q >= t.cq0+t.ncache)
				fq = q-t.ncache;
			else if(t.ncache > 0 && q+m > t.cq0)
				m = t.cq0-q;	# up to the typing
			if(m > BUFSIZE)
				m = BUFSIZE;
			t.file.buf.read(fq, r, 0, m);
			s += r.s[0:m];
		}
		q += m;
	}
	utils->strfree(r);
	return s;
}

Text.bswidth(t : self ref Text, c : int) : int
{
	q, eq : int;
	r : int;
	skipping : int;

	# there is known to be at least one character to erase 
	if(c == 16r08)	# ^H: erase character 
		return 1;
	q = t.q0;
	skipping = TRUE;
	while(q > 0){
		r = t.readc(q-1);
		if(r == '\n'){		# eat at most one more character 
			if(q == t.q0)	# eat the newline 
				--q;
			break; 
		}
		if(c == 16r17){
			eq = isalnum(r);
			if(eq && skipping)	# found one; stop skipping 
				skipping = FALSE;
			else if(!eq && !skipping)
				break;
		}
		--q;
	}
	return t.q0-q;
}

Text.filewidth(t: self ref Text, q0, oneelement: int): int
{
	q: int;
	r: int;
	
	q = q0;
	while(q > 0){
		r = t.readc(q-1);
		if(r <= ' ')
			break;
		if(oneelement && r == '/')
			break;
		--q;
	}
	return q0-q;
}

Text.complete(t: self ref Text): string
{

	if(t.q0<t.file.buf.nc && t.readc(t.q0) > ' ')
		return nil;
	nstr := t.filewidth(t.q0, 1);
	npath := t.filewidth(t.q0-nstr, 0);
	
	q := t.q0-nstr;
	str := "";
	path := "";
	for(i:=0; i<nstr; i++)
		str[i] = t.readc(q++);
	q = t.q0-nstr-npath;
	for(i=0; i<npath; i++)
		path[i] = t.readc(q++);
	n : int;
	if(npath>0 && path[0]=='/')
		dir:=path;
	else{
		(dir, n) = dirname(t, nil, 0);
		if(len dir == 0)
			dir = ".";
		dir = dir + "/" + path;
		(dir, nil) = lookx->cleanname(dir, len dir);
	}
	if(complete == nil)
		return nil;
	(c, err) := complete->complete(dir, str);
	if(c == nil){
		warning(nil, sprint("error attempting complete: %s\n", err));
		return nil;
	}
	if(!c.advance){
		if(len dir > 0 && dir[len dir - 1] != '/')
			s := "/";
		else
			s = "";
		
		if(c.nmatch)
			match := "";
		else
			match = ": no matches in:";
			
		warning(nil, sprint("%s%s%s*%s\n",dir, s, str, match));
		for(i=0; i<c.nmatch; i++)
			warning(nil, sprint(" %s\n", c.filename[i]));
	}

	if(c.advance)
		return c.str;
	else
		return nil;
	
	return nil;
}

scrollup(t: ref Text, n: int)
{
	q0 := t.backnl(t.org, n);
	t.setorigin(q0, FALSE);
}

scrolldown(t: ref Text, n: int)
{
	q0 := t.org+frcharofpt(t.frame, (t.frame.r.min.x, t.frame.r.min.y+n*t.frame.font.height));
	t.setorigin(q0, FALSE);
}

Text.typex(t : self ref Text, r : int, echomode : int)
{
	q0, q1 : int;
	nnb, nb, n, i : int;
	u : ref Text;
	rp : string;

	if(alphabet != ALPHA_LATIN)
		r = transc(r, alphabet);
	# A document scrolls, a page browsed takes keys in a form field,
	# a binary document's text is not typed into; anything else goes
	# back to the text (docview(2))
	if(t.what == Body && t.w != nil && t.w.doc != nil){
		if(docview->shown(t.w)){
			if(docview->key(t.w, r))
				return;
		}else if(docview->readonly(t.w) && !isscroll(r))
			return;
	}
	if (echomode == EM_RAW && t.what == Body) {
		if (t.w != nil) {
			s := "a";
			s[0] = r;
			t.w.event(sprint("R0 0 0 1 %s\n", s));
		}
		return;
	}

	rp[0] = r;

#TAG
# Used to disallow \n in tag here.
# Also if typing in tag, mark that resize might be necessary.

	if(t.what!=Body && t.what != Tag && r=='\n')
		return;
	if(t.what == Tag)
		t.w.tagsafe = FALSE;
# END TAG

	if(t.what == Tag)
	case(r){
		Keyboard->Down or Dat->Kscrolldown=>
			if(!t.w.tagexpand){
				t.w.tagexpand = TRUE;
				t.w.reshape(t.w.r, FALSE, TRUE);
			}
			return;
		Keyboard->Up or Dat->Kscrollup =>
			if(t.w.tagexpand){
				t.w.tagexpand = FALSE;
				t.w.taglines = 1;
				t.w.reshape(t.w.r, FALSE, TRUE);
			}
			return;
		Keyboard->Left or Keyboard->Right => # handled below
			;
	}
	
	case(r){
		Dat->Kscrolldown=>
			if(t.what == Body)
				scrolldown(t, 2);
			return;
		Dat->Kscrollup =>
			if(t.what == Body)
				scrollup(t, 4);
			return;
		Keyboard->Down=>
			typecommit(t);
			nnb=0;
			if (t.q0 > 0 && (t.readc(t.q0-1) != '\n'))
				nnb = t.bswidth(16r15);
			if(t.navoffset == 0)
				t.navoffset = nnb;
			else
				nnb = t.navoffset;
			q0 = t.q0;
			while (q0 < t.file.buf.nc && (t.readc(q0) != '\n'))
				q0++;
			if(q0 < t.file.buf.nc && (t.readc(q0) == '\n'))
				q0++;
			while(q0 < t.file.buf.nc && (t.readc(q0) != '\n') && nnb > 0){
				nnb--;
				q0++;
			}
			t.show (q0, q0);
			return;
		Keyboard->Up=>
			typecommit(t);
			# go to where ^U would erase, if not already at BOL
			nnb=0;
			if (t.q0 > 0 && (t.readc(t.q0-1) != '\n'))
				nnb = t.bswidth(16r15);
			q0 = t.q0 - nnb - 1;
			if(q0 < 0)
				return;
			if(t.navoffset == 0)
				t.navoffset = nnb;
			else
				nnb = t.navoffset;
			while(q0 > 0 && (t.readc(q0-1) != '\n'))
				q0--;
			while(q0 < t.file.buf.nc && (t.readc(q0) != '\n') && nnb > 0){
				nnb--;
				q0++;
			}
			t.show (q0, q0);
			return;
		Keyboard->Pgdown =>
			scrolldown(t, 2*t.frame.maxlines/3);
			return;
		Keyboard->Pgup =>
			scrollup(t, 2*t.frame.maxlines/3);
			return;
		Keyboard->Left =>
			typecommit(t);
			if(t.q0 != t.q1)
				t.show(t.q0, t.q0);
			else if(t.q0 != 0)
				t.show(t.q0-1, t.q0-1);
			t.navoffset = 0;
			return;
		Keyboard->Right =>
			typecommit(t);
			if(t.q0 != t.q1)
				t.show(t.q1, t.q1);
			else if(t.q1 != t.file.buf.nc)
				t.show(t.q1+1, t.q1+1);
			t.navoffset = 0;
			return;
		16r06 or Keyboard->Ins =>
			rp = t.complete();
			if(rp == nil)
				return;
			break;
		 16r10 or Keyboard->Home =>
			typecommit(t);
			t.show(0,0);
			return;
		 16r11 or Keyboard->End=>
			typecommit(t);
			t.show(t.file.buf.nc,t.file.buf.nc);
			return;
		16r01 => # ^A: beginning of line
			typecommit(t);
			# go to where ^U would erase, if not already at BOL
			nnb=0;
			if (t.q0 > 0 && (t.readc(t.q0-1) != '\n'))
				nnb = t.bswidth(16r15);
			t.show (t.q0-nnb, t.q0-nnb);
			return;
		16r05 => # ^E: end of line
			typecommit(t);
			q0 = t.q0;
			while (q0 < t.file.buf.nc && (t.readc(q0) != '\n'))
				q0++;
			t.show (q0, q0);
			return;
		16r03 => # ^C: copy
			typecommit(t);
			exec->cut(t, nil, TRUE, FALSE);
			return;
		16r1A => # ^Z: undo
			typecommit(t);
			exec->undo(t, TRUE);
			return;
		16r13 => # ^S: saves
			typecommit(t);
			exec->put(t, nil, nil, 0);
			return;
	}
	if(t.what == Body){
		seq++;
		t.file.mark();
	}
	case(r){
	# in the text typed in, as Acme's: from a tag they went to the
	# body, whose own typing, not committed, the cut or paste then
	# tripped over (error: Xenith gone)
	16r18 => # ^X: cut
		typecommit(t);
		exec->cut(t, t, TRUE, TRUE);
		return;
	16r16 => # ^V: paste
		typecommit(t);
		exec->paste(t, t, FALSE, FALSE);
		return;
	}
	if(t.q1 > t.q0){
		if(t.ncache != 0)
			typecommit(t);
		exec->cut(t, t, TRUE, TRUE);
		t.eq0 = ~0;
		if (r == 16r08 || r == 16r7f){	# erase character : odd if a char then erased
			t.show(t.q0, t.q0);
			return;
		}
	}
	t.show(t.q0, t.q0);
	case(r){
	16r1B => # Escape key
		# what was typed since typing began, either way round: ^U and
		# ^W erase back past where it began, and a client's change
		# can leave that past the end (an inverted or overlong
		# selection broke the frame and the next read of the text)
		if(t.eq0 != ~0){
			q0 = t.eq0;
			if(q0 > t.file.buf.nc+t.ncache)
				q0 = t.file.buf.nc+t.ncache;
			if(q0 <= t.q0)
				t.setselect(q0, t.q0);
			else
				t.setselect(t.q0, q0);
		}
		if(t.ncache > 0){
			if(t.w != nil)
				t.w.commit(t);
			else
				t.commit(TRUE);
		}
		return;
	16r08 or 16r15 or 16r17 =>
		# ^H: erase character or ^U: erase line or ^W: erase word 
		if(t.q0 == 0)
			return;
if(0)	# DEBUGGING 
	for(i=0; i<t.file.ntext; i++){
		u = t.file.text[i];
		if(u.cq0!=t.cq0 && (u.ncache!=t.ncache || t.ncache!=0))
			error("text.type inconsistent caches");
	}
		typesync(t);
		nnb = t.bswidth(r);
		q1 = t.q0;
		q0 = q1-nnb;
		# every text on the file kept from filling until each has let
		# go of the typing erased, and t, which takes what is left from
		# the file, last: a Zerox done after t was filled by t's delete,
		# and committed its copy of the typing where the file had
		# become shorter (File.insert's assert: Xenith gone)
		for(i=0; i<t.file.ntext; i++)
			t.file.text[i].nofill = TRUE;
		for(j := 0; j<=t.file.ntext; j++){
			if(j == t.file.ntext)
				u = t;
			else if((u = t.file.text[j]) == t)
				continue;
			nb = nnb;
			n = u.ncache;
			if(n > 0){
				if(q1 != u.cq0+n)
					error("text.type backspace");
				if(n > nb)
					n = nb;
				u.ncache -= n;
				u.delete(q1-n, q1, FALSE);
				nb -= n;
			}
			if(u.eq0==q1 || u.eq0==~0)
				u.eq0 = q0;
			if(nb && u==t)
				u.delete(q0, q0+nb, TRUE);
			if(u != t)
				u.setselect(u.q0, u.q1);
			else
				t.setselect(q0, q0);
		}
		for(i=0; i<t.file.ntext; i++)
			t.file.text[i].nofill = FALSE;
		for(i=0; i<t.file.ntext; i++)
			t.file.text[i].fill();
		return;
	 '\n' =>
		if (t.w.autoindent) {
			# find beginning of previous line using backspace code
			nnb = t.bswidth(16r15); # ^U case
			rp[0] = r;
			for (i=0; i<nnb; i++){
				r = t.readc(t.q0-nnb+i);
				if (r != ' ' && r != '\t')
					break;
				rp[len rp] = r;
			}
		}
		break; # fall through to normal code
	16r7f or Keyboard->Del =>
		# Delete character - forward delete
		typecommit(t);
		if(t.q0 >= t.file.buf.nc)
			return;
		nnb = 1;
		q0 = t.q0;
		q1 = q0+nnb;
		for(i=0; i<t.file.ntext; i++){
			u = t.file.text[i];
			if (u!=t)
				u.commit(FALSE);
			u.nofill = TRUE;
			if(u.eq0==q1 || u.eq0==~0)
				u.eq0 = q0;
			if(u==t)
				u.delete(q0, q1, TRUE);
			if(u != t)
				u.setselect(u.q0, u.q1);
			else
				t.setselect(q0, q0);
			u.nofill = FALSE;
		}
		for(i=0; i<t.file.ntext; i++)
			t.file.text[i].fill();
		return;
	}
	# a key keyboard.h gives that no case above took (a function key,
	# Print, an Alt combination) is not a character: it was typed as a
	# private-use glyph
	if(r >= Keyboard->Spec && r <= Keyboard->Specend)
		return;
	# otherwise ordinary character; just insert, typically in caches of all texts 
	typesync(t);
if(0)	# DEBUGGING 
	for(i=0; i<t.file.ntext; i++){
		u = t.file.text[i];
		if(u.cq0!=t.cq0 && (u.ncache!=t.ncache || t.ncache!=0))
			error("text.type inconsistent caches");
	}
	for(i=0; i<t.file.ntext; i++){
		u = t.file.text[i];
		if(u.eq0 == ~0)
			u.eq0 = t.q0;
		if(u.ncache == 0)
			u.cq0 = t.q0;
		else if(t.q0 != u.cq0+u.ncache)
			error("text.type cq1");
		
		# Change the tag before we add to ncache,
		# so that if the window body is resized the
		# commit will not find anything in ncache.
#		if(u.what==Body && u.ncache == 0){
#			u.needundo = TRUE;
#			t.w.settag();
#			u.needundo=FALSE;
#		}
		u.insert(t.q0, rp, len rp, FALSE, echomode);
		if(u != t)
			u.setselect(u.q0, u.q1);
		for (j:=0; j < len rp; j++)
			u.cache[u.ncache++] = rp[j];
		#sys->print("insert nnb:%d rp[%d]:%s.\n", nnb, len rp, rp);
	}
	t.setselect(t.q0+len rp, t.q0+len rp);
	if(r=='\n' && t.w!=nil)
		t.w.commit(t);
}

Text.commit(t : self ref Text, tofile : int)
{
	if(t.ncache == 0)
		return;
	if(tofile){
		loadrest(t.file);	# its fill commits the typing itself
		if(t.ncache == 0)
			return;
		t.file.insert(t.cq0, t.cache, t.ncache);
	}
	if(t.what == Body){
		t.w.dirty = TRUE;
		t.w.utflastqid = -1;
	}
	t.ncache = 0;
}

# A file still loading in the background (Text.loadx) read in to its
# end at once, before its text is changed, written or read whole by a
# client: what an edit's addresses, a Put and a read see is all of it.
# A Put while it loaded wrote what had come so far over the file, and an
# edit moved the place the next chunk went in. The load's chunks still
# on their way are dropped, as its operation is no longer the window's
# (asyncload in xenith.b).
loadrest(f : ref File)
{
	w : ref Window;

	if(f == nil)
		return;
	for(i := 0; i < f.ntext; i++){
		u := f.text[i].w;
		# a body's file: a tag's is changed while its body loads
		if(u != nil && f.text[i] == u.body && u.asyncload != nil && !u.isdir){
			w = u;
			break;
		}
	}
	if(w == nil)
		return;
	op := w.asyncload;
	w.asyncload = nil;
	asyncio->asynccancel(op);
	if(op.stream){
		# on the file the load read: a stream's place is its own
		streamrest(f, op, op.fd);
		op.fd = nil;
	}else if((fd := sys->open(op.path, Sys->OREAD)) == nil)
		warning(nil, sys->sprint("%s: the rest not read: %r\n", op.path));
	else{
		sys->seek(fd, big op.nbytes, Sys->SEEKSTART);
		f.buf.loadx(op.q0+op.nrunes, fd);
	}
	f.unread = FALSE;
	w.dirty = FALSE;
	w.settag();
	for(i = 0; i < f.ntext; i++){
		f.text[i].fill();
		scrdraw(f.text[i]);
	}
}

# The rest of a file that may never end (Text.loadx's stream), read by
# a proc of its own for Streamwait at most: whatever has not come by
# then (a read still waiting, a file that never stops giving) is taken
# as no more to come, and the proc killed, rather than holding Xenith
# for ever. What it read is put in,
# and the load is over: the window holds what came, as text like any
# other (a client working on it wants all of it, and there is no all).
Streamwait: con 1000;

streamrest(f: ref File, op: ref Asyncio->AsyncOp, fd: ref Sys->FD)
{
	if(fd == nil)
		return;
	c := chan[1] of (int, array of byte);
	spawn streamread(fd, c);
	(pid, nil) := <-c;
	data := array[0] of byte;
	t := chan[1] of int;
	spawn streamtimer(t);
	for(;;){
		alt{
		(n, b) := <-c =>
			if(n <= 0){
				pid = 0;
				break;
			}
			nd := array[len data + n] of byte;
			nd[0:] = data;
			nd[len data:] = b[0:n];
			data = nd;
			continue;
		<-t =>
			;
		}
		break;
	}
	if(pid > 0){
		kfd := sys->open(sys->sprint("#p/%d/ctl", pid), Sys->OWRITE);
		if(kfd != nil)
			sys->fprint(kfd, "kill");
	}
	nb := sys->utfbytes(data, len data);
	if(nb > 0){
		s := string data[0:nb];
		f.buf.insert(op.q0+op.nrunes, s, len s);
	}
}

streamread(fd: ref Sys->FD, c: chan of (int, array of byte))
{
	c <-= (sys->pctl(0, nil), nil);
	for(;;){
		b := array[Dat->Maxblock] of byte;
		n := sys->read(fd, b, len b);
		c <-= (n, b);
		if(n <= 0)
			return;
	}
}

streamtimer(t: chan of int)
{
	sys->sleep(Streamwait);
	t <-= 1;
}

# Typing not yet in the file put there before the file is changed: it
# already holds its place in the text, so the change's addresses stay
# right. An error here (Xenith gone) was the cost of a change made
# while typing was held: a command written to the event file, Paste in
# a tag after typing in the body, a key and a click crossing in time.
# A tag's own typing alone: its window's commit can rename it, and so
# rewrite the tag under the change.
cachecommit(t: ref Text)
{
	if(t.what == Body && t.w != nil)
		t.w.commit(t);
	else
		t.commit(TRUE);
}

# Commit typing in every window on the file, not t's alone: a Zerox
# (or a Render of one) keeps its own copy of what is being typed, and
# a copy left behind no longer matches where the next key goes in.
typecommit(t: ref Text)
{
	if(t.w != nil)
		t.w.commit(t);
	else
		t.commit(TRUE);
}

# A window's copy of the typing must end where t types next; one that
# does not has gone stale. Say so and commit them all, rather than let
# Text.type's checks below take the editor down with the edit.
typesync(t: ref Text)
{
	for(i:=0; i<t.file.ntext; i++){
		u := t.file.text[i];
		if(u.ncache > 0 && u.cq0+u.ncache != t.q0){
			# commit before warning: the Errors window it may open
			# reshapes this column, and a redraw then would put a
			# stale copy into the file a second time
			typecommit(t);
			# an Errors window opening takes the pointer, and the
			# typing would follow it; keep both where they were
			p := mouse.xy;
			warning(nil, "typing went out of step between windows on "+t.file.name+"; recovered\n");
			graph->cursorset(p);
			return;
		}
	}
}

clicktext : ref Text;
clickmsec : int = 0;
selecttext : ref Text;
selectq : int = 0;

#
# called from frame library
#
 
framescroll(f : ref Frame, dl : int)
{
	if(f != selecttext.frame)
		error("frameselect not right frame");
	selecttext.framescroll(dl);
}

Text.framescroll(t : self ref Text, dl : int)
{
	q0 : int;

	if(dl == 0){
		scrl->scrsleep(100);
		return;
	}
	if(dl < 0){
		q0 = t.backnl(t.org, -dl);
		if(selectq > t.org+t.frame.p0)
			t.setselect0(t.org+t.frame.p0, selectq);
		else
			t.setselect0(selectq, t.org+t.frame.p0);
	}else{
		if(t.org+t.frame.nchars == t.file.buf.nc)
			return;
		q0 = t.org+frcharofpt(t.frame, (t.frame.r.min.x, t.frame.r.min.y+dl*t.frame.font.height));
		if(selectq > t.org+t.frame.p1)
			t.setselect0(t.org+t.frame.p1, selectq);
		else
			t.setselect0(selectq, t.org+t.frame.p1);
	}
	t.setorigin(q0, TRUE);
}


Text.select(t : self ref Text, double : int)
{
	q0, q1 : int;
	b, x, y : int;
	state : int;

	t.navoffset = 0;
	selecttext = t;
	#
	# To have double-clicking and chording, we double-click
	# immediately if it might make sense.
	#
	 
	b = mouse.buttons;
	q0 = t.q0;
	q1 = t.q1;
	selectq = t.org+frcharofpt(t.frame, mouse.xy);
	if(double || (clicktext==t && mouse.msec-clickmsec<500))
	if(q0==q1 && selectq==q0){
		(q0, q1) = t.doubleclick(q0, q1);
		t.setselect(q0, q1);
		bflush();
		x = mouse.xy.x;
		y = mouse.xy.y;
		# stay here until something interesting happens 
		do
			frgetmouse();
		while(mouse.buttons==b && utils->abs(mouse.xy.x-x)<3 && utils->abs(mouse.xy.y-y)<3);
		mouse.xy.x = x;	# in case we're calling frselect 
		mouse.xy.y = y;
		q0 = t.q0;	# may have changed 
		q1 = t.q1;
		selectq = q0;
	}
	if(mouse.buttons == b){
		t.frame.scroll = 1;
		frselect(t.frame, mouse);
		# horrible botch: while asleep, may have lost selection altogether 
		if(selectq > t.file.buf.nc)
			selectq = t.org + t.frame.p0;
		t.frame.scroll = 0;
		if(selectq < t.org)
			q0 = selectq;
		else
			q0 = t.org + t.frame.p0;
		if(selectq > t.org+t.frame.nchars)
			q1 = selectq;
		else
			q1 = t.org+t.frame.p1;
	}
	if(q0 == q1){
		if(q0==t.q0 && (double || clicktext==t && mouse.msec-clickmsec<500)){
			(q0, q1) = t.doubleclick(q0, q1);
			clicktext = nil;
		}else{
			clicktext = t;
			clickmsec = mouse.msec;
		}
	}else
		clicktext = nil;
	t.setselect(q0, q1);
	bflush();
	state = 0;	# undo when possible; +1 for cut, -1 for paste 
	while(mouse.buttons){
		mouse.msec = 0;
		b = mouse.buttons;
		if(b & 6){
			if(state==0 && t.what==Body){
				seq++;
				t.w.body.file.mark();
			}
			if(b & 2){
				if(state==-1 && t.what==Body){
					t.w.undo(TRUE);
					t.setselect(q0, t.q0);
					state = 0;
				}else if(state != 1){
					exec->cut(t, t, TRUE, TRUE);
					state = 1;
				}
			}else{
				if(state==1 && t.what==Body){
					t.w.undo(TRUE);
					t.setselect(q0, t.q1);
					state = 0;
				}else if(state != -1){
					exec->paste(t, t, TRUE, FALSE);
					state = -1;
				}
			}
			scrdraw(t);
			utils->clearmouse();
		}
		bflush();
		while(mouse.buttons == b)
			frgetmouse();
		clicktext = nil;
	}
}

Text.show(t : self ref Text, q0 : int, q1 : int)
{
	qe : int;
	nl : int;
	q : int;

	if(t.what != Body && t.what != Tag)
		return;
	if(t.w!=nil && t.frame.maxlines==0)
		t.col.grow(t.w, 1, 0);
	t.setselect(q0, q1);
	qe = t.org+t.frame.nchars;
	if(t.org<=q0 && (q0<qe || (q0==qe && qe==t.file.buf.nc+t.ncache)))
		scrdraw(t);
	else{
		if(t.w.nopen[Dat->QWevent]>byte 0)
			nl = 3*t.frame.maxlines/4;
		else
			nl = t.frame.maxlines/4;
		q = t.backnl(q0, nl);
		# avoid going backwards if trying to go forwards - long lines! 
		if(!(q0>t.org && q<t.org))
			t.setorigin(q, TRUE);
		while(q0 > t.org+t.frame.nchars)
			t.setorigin(t.org+1, FALSE);
	}
}

region(a, b : int) : int
{
	if(a < b)
		return -1;
	if(a == b)
		return 0;
	return 1;
}

selrestore(f : ref Frame, pt0 : Point, p0 : int, p1 : int)
{
	if(p1<=f.p0 || p0>=f.p1){
		# no overlap
		frdrawsel0(f, pt0, p0, p1, f.cols[BACK], f.cols[TEXT]);
		return;
	}
	if(p0>=f.p0 && p1<=f.p1){
		# entirely inside
		frdrawsel0(f, pt0, p0, p1, f.cols[HIGH], f.cols[HTEXT]);
		return;
	}
	# they now are known to overlap
	# before selection
	if(p0 < f.p0){
		frdrawsel0(f, pt0, p0, f.p0, f.cols[BACK], f.cols[TEXT]);
		p0 = f.p0;
		pt0 = frptofchar(f, p0);
	}
	# after selection
	if(p1 > f.p1){
		frdrawsel0(f, frptofchar(f, f.p1), f.p1, p1, f.cols[BACK], f.cols[TEXT]);
		p1 = f.p1;
	}
	# inside selection
	frdrawsel0(f, pt0, p0, p1, f.cols[HIGH], f.cols[HTEXT]);
}

Text.setselect(t : self ref Text, q0 : int, q1 : int)
{
	p0, p1 : int;

	# t.p0 and t.p1 are always right; t.q0 and t.q1 may be off 
	t.q0 = q0;
	t.q1 = q1;
	# compute desired p0,p1 from q0,q1
	p0 = q0-t.org;
	p1 = q1-t.org;
	if(p0 < 0)
		p0 = 0;
	if(p1 < 0)
		p1 = 0;
	if(p0 > t.frame.nchars)
		p0 = t.frame.nchars;
	if(p1 > t.frame.nchars)
		p1 = t.frame.nchars;
	if(p0==t.frame.p0 && p1==t.frame.p1)
		return;
	# screen disagrees with desired selection
	if(t.frame.p1<=p0 || p1<=t.frame.p0 || p0==p1 || t.frame.p1==t.frame.p0){
		# no overlap or too easy to bother trying
		frdrawsel(t.frame, frptofchar(t.frame, t.frame.p0), t.frame.p0, t.frame.p1, 0);
		frdrawsel(t.frame, frptofchar(t.frame, p0), p0, p1, 1);
		t.frame.p0 = p0;
		t.frame.p1 = p1;
		return;
	}
	# overlap; avoid unnecessary painting
	if(p0 < t.frame.p0){
		# extend selection backwards
		frdrawsel(t.frame, frptofchar(t.frame, p0), p0, t.frame.p0, 1);
	}else if(p0 > t.frame.p0){
		# trim first part of selection
		frdrawsel(t.frame, frptofchar(t.frame, t.frame.p0), t.frame.p0, p0, 0);
	}
	if(p1 > t.frame.p1){
		# extend selection forwards
		frdrawsel(t.frame, frptofchar(t.frame, t.frame.p1), t.frame.p1, p1, 1);
	}else if(p1 < t.frame.p1){
		# trim last part of selection
		frdrawsel(t.frame, frptofchar(t.frame, p1), p1, t.frame.p1, 0);
	}
	t.frame.p0 = p0;
	t.frame.p1 = p1;
}

Text.setselect0(t : self ref Text, q0 : int, q1 : int)
{
	t.q0 = q0;
	t.q1 = q1;
}

xselect(f : ref Frame, mc : ref Draw->Pointer, col, colt : ref Image) : (int, int)
{
	p0, p1, q, tmp : int;
	mp, pt0, pt1, qt : Point;
	reg, b : int;

	# when called button 1 is down
	mp = mc.xy;
	b = mc.buttons;

	# remove tick
	if(f.p0 == f.p1)
		frtick(f, frptofchar(f, f.p0), 0);
	p0 = p1 = frcharofpt(f, mp);
	pt0 = frptofchar(f, p0);
	pt1 = frptofchar(f, p1);
	reg = 0;
	frtick(f, pt0, 1);
	do{
		q = frcharofpt(f, mc.xy);
		if(p1 != q){
			if(p0 == p1)
				frtick(f, pt0, 0);
			if(reg != region(q, p0)){	# crossed starting point; reset
				if(reg > 0)
					selrestore(f, pt0, p0, p1);
				else if(reg < 0)
					selrestore(f, pt1, p1, p0);
				p1 = p0;
				pt1 = pt0;
				reg = region(q, p0);
				if(reg == 0)
					frdrawsel0(f, pt0, p0, p1, col, colt);
			}
			qt = frptofchar(f, q);
			if(reg > 0){
				if(q > p1)
					frdrawsel0(f, pt1, p1, q, col, colt);
				else if(q < p1)
					selrestore(f, qt, q, p1);
			}else if(reg < 0){
				if(q > p1)
					selrestore(f, pt1, p1, q);
				else
					frdrawsel0(f, qt, q, p1, col, colt);
			}
			p1 = q;
			pt1 = qt;
		}
		if(p0 == p1)
			frtick(f, pt0, 1);
		bflush();
		frgetmouse();
	}while(mc.buttons == b);
	if(p1 < p0){
		tmp = p0;
		p0 = p1;
		p1 = tmp;
	}
	pt0 = frptofchar(f, p0);
	if(p0 == p1)
		frtick(f, pt0, 0);
	selrestore(f, pt0, p0, p1);
	# restore tick
	if(f.p0 == f.p1)
		frtick(f, frptofchar(f, f.p0), 1);
	bflush();
	return (p0, p1);
}

Text.select23(t : self ref Text, q0 : int, q1 : int, high, low : ref Image, mask : int) : (int, int, int)
{
	p0, p1 : int;
	buts : int;

	(p0, p1) = xselect(t.frame, mouse, high, low);
	buts = mouse.buttons;
	if((buts & mask) == 0){
		q0 = p0+t.org;
		q1 = p1+t.org;
	}
	while(mouse.buttons)
		frgetmouse();
	return (buts, q0, q1);
}

Text.select2(t : self ref Text, q0 : int, q1 : int) : (int, ref Text, int, int)
{
	buts : int;
	
	(buts, q0, q1) = t.select23(q0, q1, xenith->but2col, xenith->but2colt, 4);
	if(buts & 4)
		return (0, nil, q0, q1);
	if(buts & 1)	# pick up argument 
		return (1, dat->argtext, q0, q1);
	return (1, nil, q0, q1);
}

Text.select3(t : self ref Text, q0 : int, q1 : int) : (int, int, int)
{
	buts : int;
	
	(buts, q0, q1) = t.select23(q0, q1, xenith->but3col, xenith->but3colt, 1|2);
	return (buts == 0, q0, q1);
}

left := array[4] of {
	"{[(<«",
	"\n",
	"'\"`",
	nil
};
right := array[4] of {
	"}])>»",
	"\n",
	"'\"`",
	nil
};

Text.doubleclick(t : self ref Text, q0 : int, q1 : int) : (int, int)
{
	c, i : int;
	r, l : string;
	p : int;
	q : int;
	res : int;

	for(i=0; left[i]!=nil; i++){
		q = q0;
		l = left[i];
		r = right[i];
		# try matching character to left, looking right 
		if(q == 0)
			c = '\n';
		else
			c = t.readc(q-1);
		p = utils->strchr(l, c);
		if(p >= 0){
			(res, q) = t.clickmatch(c, r[p], 1, q);
			if (res)
				q1 = q-(c!='\n');
			return (q0, q1);
		}
		# try matching character to right, looking left 
		if(q == t.file.buf.nc)
			c = '\n';
		else
			c = t.readc(q);
		p = utils->strchr(r, c);
		if(p >= 0){
			(res, q) = t.clickmatch(c, l[p], -1, q);
			if (res){
				q1 = q0+(q0<t.file.buf.nc && c=='\n');
				q0 = q;
				if(c!='\n' || q!=0 || t.readc(0)=='\n')
					q0++;
			}
			return (q0, q1);
		}
	}
	# try filling out word to right 
	while(q1<t.file.buf.nc && isalnum(t.readc(q1)))
		q1++;
	# try filling out word to left 
	while(q0>0 && isalnum(t.readc(q0-1)))
		q0--;
	return (q0, q1);
}

Text.clickmatch(t : self ref Text, cl : int, cr : int, dir : int, q : int) : (int, int)
{
	c : int;
	nest : int;

	nest = 1;
	for(;;){
		if(dir > 0){
			if(q == t.file.buf.nc)
				break;
			c = t.readc(q);
			q++;
		}else{
			if(q == 0)
				break;
			q--;
			c = t.readc(q);
		}
		if(c == cr){
			if(--nest==0)
				return (1, q);
		}else if(c == cl)
			nest++;
	}
	return (cl=='\n' && nest==1, q);
}

Text.forwnl(t : self ref Text, p : int, n : int) : int
{
	i, j : int;

	e := t.file.buf.nc-1;
	i = n;
	while(i-- > 0 && p<e){
		++p;
		if(p == e)
			break;
		for(j=128; --j>0 && p<e; p++)
			if(t.readc(p)=='\n')
				break;
	}
	return p;
}

Text.backnl(t : self ref Text, p : int, n : int) : int
{
	i, j : int;

	# look for start of this line if n==0 
	if(n==0 && p>0 && t.readc(p-1)!='\n')
		n = 1;
	i = n;
	while(i-- > 0 && p>0){
		--p;	# it's at a newline now; back over it 
		if(p == 0)
			break;
		# at 128 chars, call it a line anyway 
		for(j=128; --j>0 && p>0; p--)
			if(t.readc(p-1)=='\n')
				break;
	}
	return p;
}

Text.setorigin(t : self ref Text, org : int, exact : int)
{
	i, a : int;
	r : ref Astring;
	n : int;

	t.frame.b.flush(Flushoff);
	if(org>0 && !exact){
		# org is an estimate of the char posn; find a newline 
		# don't try harder than 256 chars 
		for(i=0; i<256 && org<t.file.buf.nc; i++){
			if(t.readc(org) == '\n'){
				org++;
				break;
			}
			org++;
		}
	}
	a = org-t.org;
	fixup := 0;
	if(a>=0 && a<t.frame.nchars){
		frdelete(t.frame, 0, a);
		fixup = 1;		# frdelete can leave end of last line in wrong selection mode; it doesn't know what follows 
	}
	else if(a<0 && -a<t.frame.nchars){
		n = t.org - org;
		s := t.readtext(org, n);
		frinsert(t.frame, s, n, 0);
	}else
		frdelete(t.frame, 0, t.frame.nchars);
	t.org = org;
	t.fill();
	scrdraw(t);
	t.setselect(t.q0, t.q1);
	if(fixup && t.frame.p1 > t.frame.p0)
		frdrawsel(t.frame, frptofchar(t.frame, t.frame.p1-1), t.frame.p1-1, t.frame.p1, 1);
	t.frame.b.flush(Flushon);
}

Text.reset(t : self ref Text)
{
	t.file.seq = 0;
	t.eq0 = ~0;
	t.ncache = 0;	# typing held goes with the text it was typed in
	# do t.delete(0, t.nc, TRUE) without building backup stuff 
	t.setselect(t.org, t.org);
	frdelete(t.frame, 0, t.frame.nchars);
	t.org = 0;
	t.q0 = 0;
	t.q1 = 0;
	t.file.reset();
	t.file.buf.reset();
}

# A key that moves about the text without changing it
isscroll(r : int) : int
{
	case r {
	Dat->Kscrollup or Dat->Kscrolldown or Keyboard->Up or Keyboard->Down or
	Keyboard->Left or Keyboard->Right or Keyboard->Pgup or Keyboard->Pgdown or
	Keyboard->Home or Keyboard->End =>
		return 1;
	}
	return 0;
}
