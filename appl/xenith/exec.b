implement Exec;

include "common.m";

sys : Sys;
dat : Dat;
xenith : Xenith;
utils : Utils;
graph : Graph;
gui : Gui;
lookx : Look;
bufferm : Bufferm;
textm : Textm;
scrl : Scroll;
filem : Filem;
windowm : Windowm;
rowm : Rowm;
columnm : Columnm;
fsys : Fsys;
editm: Edit;
asyncio: Asyncio;
docview : Docview;

Dir, OREAD, OWRITE : import Sys;
formatmod : Format;
framem : Framem;
EVENTSIZE, QWaddr, QWdata, QWevent, Astring, CHAPPEND : import dat;
Lock, Reffont, Ref, seltext, seq, row : import dat;
warning, error, skipbl, findbl, stralloc, strfree, strncmp, exec : import utils;
dirname : import lookx;
Body, Text : import textm;
File : import filem;
sprint : import sys;
TRUE, FALSE, XXX, BUFSIZE : import Dat;
Buffer : import bufferm;
Row, allwindows : import rowm;
Column : import columnm;
Window : import windowm;
setalphabet: import textm;

# snarfbuf : ref Buffer;

init(mods : ref Dat->Mods)
{
	sys = mods.sys;
	dat = mods.dat;
	xenith = mods.xenith;
	utils = mods.utils;
	graph = mods.graph;
	gui = mods.gui;
	lookx = mods.look;
	bufferm = mods.bufferm;
	textm = mods.textm;
	scrl = mods.scroll;
	filem = mods.filem;
	rowm = mods.rowm;
	framem = mods.framem;
	windowm = mods.windowm;
	columnm = mods.columnm;
	fsys = mods.fsys;
	editm = mods.edit;
	asyncio = mods.asyncio;
	docview = mods.docview;

	snarfbuf = bufferm->newbuffer();
}

Exectab : adt {
	name : string;
	fun : int;
	mark : int;
	flag1 : int;
	flag2 : int;
};

F_ALPHABET, F_CUT, F_DEL, F_DELCOL, F_DUMP, F_EDIT, F_EXITX, F_FONTX, F_GET, F_ID, F_INCL, F_INDENT, F_KILL, F_LIMBO, F_LINENO, F_LOCAL, F_LOOK, F_NEW, F_NEWCOL, F_PASTE, F_PUT, F_PUTALL, F_RENDER, F_LIVE, F_UNDO, F_SEND, F_SORT, F_TAB, F_ZEROX, F_THEME, F_WEB, F_WRAP : con iota;

exectab := array[] of {
	Exectab ( "Alphabet",	F_ALPHABET,	FALSE,	XXX,		XXX		),
	Exectab ( "Back",		F_WEB,		FALSE,	0,		XXX		),
	Exectab ( "Cut",		F_CUT,		TRUE,	TRUE,	TRUE	),
	Exectab ( "Del",			F_DEL,		FALSE,	FALSE,	XXX		),
	Exectab ( "Delcol",		F_DELCOL,	FALSE,	XXX,		XXX		),
	Exectab ( "Delete",		F_DEL,		FALSE,	TRUE,	XXX		),
	Exectab ( "Dump",		F_DUMP,		FALSE,	TRUE,	XXX		),
	Exectab ( "Edit",		F_EDIT,		FALSE,	XXX,		XXX		),
	Exectab ( "Exit",		F_EXITX,		FALSE,	XXX,		XXX		),
	Exectab ( "Font",		F_FONTX,		FALSE,	XXX,		XXX		),
	Exectab ( "Fwd",		F_WEB,		FALSE,	1,		XXX		),
	Exectab ( "Get",			F_GET,		FALSE,	TRUE,	XXX		),
	Exectab ( "ID",			F_ID,		FALSE,	XXX,		XXX		),
	Exectab ( "Incl",		F_INCL,		FALSE,	XXX,		XXX		),
	Exectab ( "Indent",		F_INDENT,	FALSE,	XXX,		XXX		),
	Exectab ( "Kill",			F_KILL,		FALSE,	XXX,		XXX		),
	Exectab ( "Limbo",		F_LIMBO,		FALSE,	XXX,		XXX   	),
	Exectab ( "Lineno",		F_LINENO,	FALSE,	XXX,		XXX		),
	Exectab ( "Load",		F_DUMP,		FALSE,	FALSE,	XXX		),
	Exectab ( "Live",		F_LIVE,		FALSE,	XXX,		XXX		),
	Exectab ( "Local",		F_LOCAL,		FALSE,	XXX,		XXX		),
	Exectab ( "Look",		F_LOOK,		FALSE,	XXX,		XXX		),
	Exectab ( "New",		F_NEW,		FALSE,	XXX,		XXX		),
	Exectab ( "Newcol",		F_NEWCOL,	FALSE,	XXX,		XXX		),
	Exectab ( "Paste",		F_PASTE,		TRUE,	TRUE,	XXX		),
	Exectab ( "Put",			F_PUT,		FALSE,	XXX,		XXX		),
	Exectab ( "Putall",		F_PUTALL,	FALSE,	XXX,		XXX		),
	Exectab ( "Render",		F_RENDER,	FALSE,	XXX,		XXX		),
	Exectab ( "Redo",		F_UNDO,		FALSE,	FALSE,	XXX		),
	Exectab ( "Reload",		F_WEB,		FALSE,	2,		XXX		),
	Exectab ( "Send",		F_SEND,		TRUE,	XXX,		XXX		),
	Exectab ( "Snarf",		F_CUT,		FALSE,	TRUE,	FALSE	),
	Exectab ( "Sort",		F_SORT,		FALSE,	XXX,		XXX		),
	Exectab ( "Stop",		F_WEB,		FALSE,	3,		XXX		),
	Exectab ( "Tab",		F_TAB,		FALSE,	XXX,		XXX		),
	Exectab ( "Theme",		F_THEME,		FALSE,	XXX,		XXX		),
	Exectab ( "Undo",		F_UNDO,		FALSE,	TRUE,	XXX		),
	Exectab ( "Wrap",		F_WRAP,		FALSE,	XXX,		XXX		),
	Exectab ( "Zerox",		F_ZEROX,		FALSE,	XXX,		XXX		),
	Exectab ( nil, 			0,			0,		0,		0		),
};

runfun(fun : int, et, t, argt : ref Text, flag1, flag2 : int, arg : string, narg : int)
{
	case (fun) {
		F_ALPHABET	=> alphabet(et, argt, arg, narg);
		F_CUT 	 	=> cut(et, t, flag1, flag2);
		F_DEL 		=> del(et, flag1);
		F_DELCOL	=> delcol(et);
		F_DUMP 		=> dump(argt, flag1, arg, narg);
		F_EDIT		=> edit(et, argt, arg, narg);
		F_EXITX		=> exitx();
		F_FONTX		=> fontx(et, t, argt, arg, narg);
		F_THEME		=> themex(argt, arg, narg);
		F_GET 		=> get(et, t, argt, flag1, arg, narg);
		F_ID 		=> id(et);
		F_INCL 		=> incl(et, argt, arg, narg);
		F_INDENT	=> indent(et, argt, arg, narg);
		F_WRAP	=> wrap(et, argt, arg, narg);
		F_KILL 		=> kill(argt, arg, narg);
		F_LIMBO		=> limbo(et);
		F_LINENO		=> lineno(et);
		F_LOCAL 		=> local(et, argt, arg);
		F_LOOK 		=> look(et, t, argt, arg, narg);
		F_NEW 		=> lookx->new(et, t, argt, flag1, flag2, arg, narg);
		F_NEWCOL	=> newcol(et);
		F_PASTE		=> paste(et, t, flag1, flag2);
		F_PUT		=> put(et, argt, arg, narg);
		F_PUTALL 	=> putall();
		F_RENDER	=> renderx(et, t);
		F_LIVE		=> livex(et);
		F_UNDO 		=> undo(et, flag1);
		F_SEND		=> send(et, t);
		F_SORT		=> sort(et);
		F_TAB		=> tab(et, argt, arg, narg);
		F_ZEROX		=> zerox(et, t);
		F_WEB		=> webx(et, flag1);
		*			=> error("bad case in runfun()");
	}
}	
		
lookup(r : string, n : int) : int
{
	nr : int;

	(r, n) = skipbl(r, n);
	if(n == 0)
		return -1;
	(nil, nr) = findbl(r, n);
	nr = n-nr;
	for(i := 0; exectab[i].name != nil; i++)
		if (r[0:nr] == exectab[i].name)
			return i;
	return -1;
}

isexecc(c : int) : int
{
	if(lookx->isfilec(c))
		return 1;
	return c=='<' || c=='|' || c=='>';
}

execute(t : ref Text, aq0 : int, aq1 : int, external : int, argt : ref Text)
{
	q0, q1 : int;
	r : ref Astring;
	s, dir, aa, a : string;
	e : int;
	c, n, f : int;

	q0 = aq0;
	q1 = aq1;
	if(q1 == q0 || (q1-q0) == 1){	# expand to find word (actually file name) 
		# if in selection, choose selection 
		if(t.q1>t.q0 && t.q0<=q0 && q0<=t.q1){
			q0 = t.q0;
			q1 = t.q1;
		}else{
			while(q1<t.file.buf.nc && isexecc(c=t.readc(q1)) && c!=':')
				q1++;
			while(q0>0 && isexecc(c=t.readc(q0-1)) && c!=':')
				q0--;
			if(q1 == q0)
				return;
		}
	}
	r = stralloc(q1-q0);
	t.file.buf.read(q0, r, 0, q1-q0);
	e = lookup(r.s, q1-q0);
	if(!external && t.w!=nil && t.w.nopen[QWevent]>byte 0){
		f = 0;
		if(e >= 0)
			f |= 1;
		if(q0!=aq0 || q1!=aq1){
			t.file.buf.read(aq0, r, 0, aq1-aq0);
			f |= 2;
		}
		(aa, a) = getbytearg(argt, TRUE, TRUE);
		if(a != nil){	
			if(len a > EVENTSIZE){	# too big; too bad 
				aa = a = nil;
				warning(nil, "`argument string too long\n");
				return;
			}
			f |= 8;
		}
		c = 'x';
		if(t.what == Body)
			c = 'X';
		n = aq1-aq0;
		if(n <= EVENTSIZE)
			t.w.event(sprint("%c%d %d %d %d %s\n", c, aq0, aq1, f, n, r.s[0:n]));
		else
			t.w.event(sprint("%c%d %d %d 0 \n", c, aq0, aq1, f));
		if(q0!=aq0 || q1!=aq1){
			n = q1-q0;
			t.file.buf.read(q0, r, 0, n);
			if(n <= EVENTSIZE)
				t.w.event(sprint("%c%d %d 0 %d %s\n", c, q0, q1, n, r.s[0:n]));
			else
				t.w.event(sprint("%c%d %d 0 0 \n", c, q0, q1));
		}
		if(a != nil){
			t.w.event(sprint("%c0 0 0 %d %s\n", c, len a, a));
			if(aa != nil)
				t.w.event(sprint("%c0 0 0 %d %s\n", c, len aa, aa));
			else
				t.w.event(sprint("%c0 0 0 0 \n", c));
		}
		strfree(r);
		r = nil;
		a = aa = nil;
		return;
	}
	if(e >= 0){
		if(exectab[e].mark && seltext!=nil)
		if(seltext.what == Body){
			seq++;
			seltext.w.body.file.mark();
		}
		(s, n) = skipbl(r.s, q1-q0);
		(s, n) = findbl(s, n);
		(s, n) = skipbl(s, n);
		runfun(exectab[e].fun, t, seltext, argt, exectab[e].flag1, exectab[e].flag2, s, n);
		strfree(r);
		r = nil;
		return;
	}

	if(doccommand(t.w, r.s[0:q1-q0])){
		strfree(r);
		r = nil;
		return;
	}

	(dir, n) = dirname(t, nil, 0);
	if(n==1 && dir[0]=='.'){	# sigh 
		dir = nil;
		n = 0;
	}
	(aa, a) = getbytearg(argt, TRUE, TRUE);
	if(t.w != nil)
		t.w.refx.inc();
	spawn run(t.w, r.s, dir, n, TRUE, aa, a, FALSE);
}

# The view's commands on a document: Zoom+, Zoom-, Zoom n, Fit, Fit
# page, Page n, NextPage, PrevPage, and the engine's own; 1 if s was one
doccommand(w : ref Window, s : string) : int
{
	if(w == nil || w.doc == nil)
		return 0;
	(nil, words) := sys->tokenize(s, " \t\n");
	if(words == nil)
		return 0;
	darg := "";
	for(l := tl words; l != nil; l = tl l){
		if(darg != "")
			darg += " ";
		darg += hd l;
	}
	(isdoc, derr) := docview->command(w, hd words, darg);
	if(isdoc && derr != nil)
		warning(nil, sprint("%s: %s\n", hd words, derr));
	return isdoc;
}

# A word button 2 chose where there is no text to address (a word on a
# document's drawing), executed as execute does: a built-in, a document's
# command, else a command run.  run lets go of the window when it is
# done, so it is held for it here.
executeword(t : ref Text, s : string)
{
	if(s == nil)
		return;
	e := lookup(s, len s);
	if(e >= 0){
		if(exectab[e].mark && seltext!=nil)
		if(seltext.what == Body){
			seq++;
			seltext.w.body.file.mark();
		}
		(a, n) := skipbl(s, len s);
		(a, n) = findbl(a, n);
		(a, n) = skipbl(a, n);
		runfun(exectab[e].fun, t, seltext, nil, exectab[e].flag1, exectab[e].flag2, a, n);
		return;
	}
	if(doccommand(t.w, s))
		return;
	(dir, n) := dirname(t, nil, 0);
	if(n==1 && dir[0]=='.'){	# sigh 
		dir = nil;
		n = 0;
	}
	if(t.w != nil)
		t.w.refx.inc();
	spawn run(t.w, s, dir, n, TRUE, nil, nil, FALSE);
}

printarg(argt : ref Text, q0 : int, q1 : int) : string
{
	buf : string;

	if(argt.what!=Body || argt.file.name==nil)
		return nil;
	if(q0 == q1)
		buf = sprint("%s:#%d", argt.file.name, q0);
	else
		buf = sprint("%s:#%d,#%d", argt.file.name, q0, q1);
	return buf;
}

getarg(argt : ref Text, doaddr : int, dofile : int) : (string, string, int)
{
	r : ref Astring;
	n : int;
	e : Dat->Expand;
	a : string;
	ok : int;

	if(argt == nil)
		return (nil, nil, 0);
	a = nil;
	argt.commit(TRUE);
	(ok, e) = lookx->expand(argt, argt.q0, argt.q1);
	if (ok) {
		e.bname = nil;
		if(len e.name && dofile){
			if(doaddr)
				a = printarg(argt, e.q0, e.q1);
			return (a, e.name, len e.name);
		}
		e.name = nil;
	}else{
		e.q0 = argt.q0;
		e.q1 = argt.q1;
	}
	n = e.q1 - e.q0;
	r = stralloc(n);
	argt.file.buf.read(e.q0, r, 0, n);
	if(doaddr)
		a = printarg(argt, e.q0, e.q1);
	return(a, r.s, n);
}

getbytearg(argt : ref Text, doaddr : int, dofile : int) : (string, string)
{
	r : string;
	n : int;
	aa : string;

	(aa, r, n) = getarg(argt, doaddr, dofile);
	if(r == nil)
		return (nil, nil);
	return (aa, r);
}

newcol(et : ref Text)
{
	c : ref Column;

	c = et.row.add(nil, -1);
	if(c != nil)
		c.add(nil, nil, -1).settag();
}

delcol(et : ref Text)
{
	c := et.col;
	if(c==nil || !c.clean(FALSE))
		return;
	for(i:=0; i<c.nw; i++){
		w := c.w[i];
		if(int w.nopen[QWevent]+int w.nopen[QWaddr]+int w.nopen[QWdata] > 0){
			warning(nil, sys->sprint("can't delete column; %s is running an external command\n", w.body.file.name));
			return;
		}
	}
	c.row.close(c, TRUE);
}

del(et : ref Text, flag1 : int)
{
	if(et.col==nil || et.w == nil)
		return;
	if(flag1 || et.w.body.file.ntext>1 || et.w.clean(FALSE, FALSE))
		et.col.close(et.w, TRUE);
}

sort(et : ref Text)
{
	if(et.col != nil)
		et.col.sort();
}

seqof(w: ref Window, isundo: int): int
{
	# if it's undo, see who changed with us
	if(isundo)
		return w.body.file.seq;
	# if it's redo, see who we'll be sync'ed up with
	return w.body.file.redoseq();
}

undo(et : ref Text, flag1 : int)
{
	i, j: int;
	c: ref Column;
	w: ref Window;
	seq: int;

	if(et==nil || et.w== nil)
		return;
	seq = seqof(et.w, flag1);
	# nothing to undo: every other window with nothing to undo has the
	# same seq, 0, and was undone with it
	if(seq == 0)
		return;
	# the executing window first, as Acme does: its display follows,
	# the others' do not jump
	et.w.undo(flag1);
	for(i=0; i<row.ncol; i++){
		c = row.col[i];
		for(j=0; j<c.nw; j++){
			w = c.w[j];
			if(w.body.file == et.w.body.file)
				continue;	# et.w and its Zeroxes, locked with it
			if(seqof(w, flag1) == seq){
				# the other files the same change made (Edit X):
				# locked as et.w is, so their events have an owner
				# and a client reading them does not see them change
				o := et.w.owner;
				if(o == 0)
					o = 'M';
				w.lock(o);
				# let go if it raises: in an Edit (its u) nothing
				# else would, and every window waited for it
				{
					w.undo(flag1);
				}
				exception e{
					* =>
						w.unlock();
						raise e;
				}
				w.unlock();
			}
		}
	}
}

getname(t : ref Text, argt : ref Text, arg : string, narg : int, isput : int) : string
{
	r, dir : string;
	i, n, ndir, promote : int;

	(nil, r, n) = getarg(argt, FALSE, TRUE);
	promote = FALSE;
	if(r == nil)
		promote = TRUE;
	else if(isput){
		# if are doing a Put, want to synthesize name even for non-existent file 
		# best guess is that file name doesn't contain a slash 
		promote = TRUE;
		for(i=0; i<n; i++)
			if(r[i] == '/'){
				promote = FALSE;
				break;
			}
		if(promote){
			t = argt;
			arg = r;
			narg = n;
		}
	}
	if(promote){
		n = narg;
		if(n <= 0)
			return t.file.name;
		# prefix with directory name if necessary 
		dir = nil;
		ndir = 0;
		if(n>0 && arg[0]!='/'){
			(dir, ndir) = dirname(t, nil, 0);
			# the directory's length, as Acme has it: the argument's
			# (n) took dir[0] of no directory, with an argument one
			# character long (a nil dereference)
			if(ndir==1 && dir[0]=='.'){	# sigh 
				dir = nil;
				ndir = 0;
			}
		}
		if(dir != nil){
			r = dir[0:ndir] + arg[0:n];
			dir = nil;
			n += ndir;
		}else
			r = arg[0:n];
	}
	return r;
}

zerox(et : ref Text, t : ref Text)
{
	nw : ref Window;
	c, locked : int;

	locked = FALSE;
	if(t!=nil && t.w!=nil && t.w!=et.w){
		locked = TRUE;
		c = 'M';
		if(et.w != nil)
			c = et.w.owner;
		t.w.lock(c);
	}
	if(t == nil)
		t = et;
	if(t==nil || t.w==nil)
		return;
	t = t.w.body;
	if(t.w.isdir)
		warning(nil, sprint("%s is a directory; Zerox illegal\n", t.file.name));
	else{
		nw = t.w.col.add(nil, t.w, -1);
		# ugly: fix locks so w.unlock works 
		nw.lock1(t.w.owner);
	}
	if(locked)
		t.w.unlock();
}

get(et : ref Text, t : ref Text, argt : ref Text, flag1 : int, arg : string, narg : int)
{
	name : string;
	r : string;
	i, n, dirty : int;
	w : ref Window;
	u : ref Text;
	d : Dir;
	ok : int;

	if(flag1)
		if(et==nil || et.w==nil)
			return;
	# In a browser window Get goes to the URL given, or named in the
	# tag, or reloads the page there.
	if(et.w.doc != nil && et.w.doc.v.web){
		w = et.w;
		u := "";
		if(narg > 0)
			u = arg[0:narg];
		else{
			(nil, r, n) = getarg(argt, FALSE, TRUE);
			if(r != nil)
				u = r[0:n];
		}
		if(u == nil)
			u = w.body.file.name;
		err : string;
		if(u == nil || u == w.doc.v.name)
			(nil, err) = docview->command(w, "Reload", nil);
		else
			err = docview->browse(w, u);
		if(err != nil)
			warning(nil, sprint("Get: %s\n", err));
		return;
	}
	# A document's file is opened again as what it is (its kind found
	# again from its name and first bytes)
	if(et.w.doc != nil && narg == 0 && getarg(argt, FALSE, TRUE).t1 == nil){
		w = et.w;
		name = w.body.file.name;
		if((k := docview->kind(name)) != nil && k.class == Docreg->Binary){
			if((err := docview->open(w, name, k)) != nil)
				warning(nil, sprint("Get: %s\n", err));
			return;
		}
		docview->close(w);
	}
	# Clear render mode before reloading file
	if(et.w.rendermode != 0)
		renderoff(et.w);
	# typing not yet in the file is a change, as any other: committed,
	# the window is dirty and not read over. Left, Get read the file
	# with the typing still held, which Text.loadx refused by taking
	# Xenith down (a client's get while the body was typed in)
	if(et.w.body.ncache)
		et.w.commit(et.w.body);
	if(!et.w.isdir && (et.w.body.file.buf.nc>0 && !et.w.clean(TRUE, FALSE)))
		return;
	w = et.w;
	t = w.body;
	name = getname(t, argt, arg, narg, FALSE);
	if(name == nil){
		warning(nil, "no file name\n");
		return;
	}
	if(t.file.ntext>1){
		(ok, d) = sys->stat(name);
		if (ok == 0 && d.qid.qtype & Sys->QTDIR) {
			warning(nil, sprint("%s is a directory; can't read with multiple windows on it\n", name));
			return;
		}
	}
	r = name;
	n = len name;
	# a load still under way stopped: its chunks went into the new text
	# (they are dropped by their operation, no longer the window's)
	if(w.asyncload != nil){
		asyncio->asynccancel(w.asyncload);
		w.asyncload = nil;
	}
	for(i=0; i<t.file.ntext; i++){
		u = t.file.text[i];
		# second and subsequent calls with zero an already empty buffer, but OK 
		u.reset();
		u.w.dirfree();
	}
	samename := r[0:n] == t.file.name;
	# a PDF or an image is shown as the document it is
	if((k := docview->kind(name)) != nil && k.class == Docreg->Binary){
		if(!samename)
			w.setname(name, len name);
		if((err := docview->open(w, name, k)) != nil)
			warning(nil, sprint("Get: %s\n", err));
		return;
	}
	if(w.doc != nil)
		docview->close(w);
	t.loadx(0, name, samename);
	if(samename){
		t.file.mod = FALSE;
		dirty = FALSE;
	}else{
		t.file.mod = TRUE;
		dirty = TRUE;
	}
	for(i=0; i<t.file.ntext; i++)
		t.file.text[i].w.dirty = dirty;
	name = nil;
	r = nil;
	w.settag();
	t.file.unread = FALSE;
	for(i=0; i<t.file.ntext; i++){
		u = t.file.text[i];
		u.w.tag.setselect(u.w.tag.file.buf.nc, u.w.tag.file.buf.nc);
		scrl->scrdraw(u);
	}
	# the text read again is a change to it: a window showing the file
	# as a source document (Live's, a Zerox twin's) set again if live,
	# stale if not.  Text.reset and the load go round Text.insert and
	# Text.delete, so nothing told them, and a Live window kept showing
	# the text from before (a file an agent changed, then Get).  A file
	# loading in the background is told at its end (TextComplete).
	if(w.asyncload == nil)
		docview->edited(w);
}

# the text of buf from q0 to q1, as UTF-8
textbytes(buf: ref Bufferm->Buffer, q0, q1: int): array of byte
{
	r := stralloc(BUFSIZE);
	parts: list of array of byte;
	total := 0;
	for(q := q0; q < q1; ){
		n := q1 - q;
		if(n > BUFSIZE)
			n = BUFSIZE;
		buf.read(q, r, 0, n);
		b := array of byte r.s[0:n];
		parts = b :: parts;
		total += len b;
		q += n;
	}
	strfree(r);
	data := array[total] of byte;
	for(; parts != nil; parts = tl parts){
		b := hd parts;
		total -= len b;
		data[total:] = b;
	}
	return data;
}

putfile(f: ref File, q0: int, q1: int, name: string)
{
	n : int;
	r, s : ref Astring;
	w : ref Window;
	i, q : int;
	fd : ref Sys->FD;
	d : Dir;
	ok : int;

	w = f.curtext.w;

	# Use async save for large files (>10KB) when saving entire file to its own name
	if(name == f.name && q0 == 0 && q1 == f.buf.nc && f.buf.nc > 10*1024) {
		# Cancel any existing async save
		if(w.asyncsave != nil) {
			asyncio->asynccancel(w.asyncsave);
			w.asyncsave = nil;
		}
		# Check for concurrent modifications first
		(ok, d) = sys->stat(name);
		if(ok >= 0 && (f.dev!=d.dev || f.qidpath!=d.qid.path || f.mtime<d.mtime)){
			f.dev = d.dev;
			f.qidpath = d.qid.path;
			f.mtime = d.mtime;
			if(f.unread)
				warning(nil, sys->sprint("%s not written; file already exists\n", name));
			else
				warning(nil, sys->sprint("%s modified since last read\n", name));
			return;
		}
		# Start async save, of the text as it is now: the writer has
		# its own copy, not the Buffer the window goes on using
		w.savename = name;
		w.saveseq = f.seq;
		w.savenchange = f.buf.nchange;
		w.asyncsave = asyncio->asyncsavefile(name, w.id, textbytes(f.buf, q0, q1));
		return;
	}

	# A file that may never answer (a device's, a server's, a pipe, a
	# host FIFO): created and written in the background, its writer
	# killed if the save is cancelled. Written here, a write never
	# answered (or a FIFO's open, waiting for a reader) held Xenith
	(sok, sd) := sys->stat(name);
	if(sok >= 0 && utils->isstream(sd)){
		if(w.asyncsave != nil){
			asyncio->asynccancel(w.asyncsave);
			w.asyncsave = nil;
		}
		# marked saved at its end only if it is the whole file, to its
		# own name (SaveComplete)
		w.savename = nil;
		if(name == f.name && q0 == 0 && q1 == f.buf.nc)
			w.savename = name;
		w.saveseq = f.seq;
		w.savenchange = f.buf.nchange;
		w.asyncsave = asyncio->asyncsavestream(name, w.id, textbytes(f.buf, q0, q1));
		return;
	}

	{
		if(name == f.name){
			(ok, d) = sys->stat(name);
			if(ok >= 0 && (f.dev!=d.dev || f.qidpath!=d.qid.path || f.mtime<d.mtime)){
				f.dev = d.dev;
				f.qidpath = d.qid.path;
				f.mtime = d.mtime;
				if(f.unread)
					warning(nil, sys->sprint("%s not written; file already exists\n", name));
				else
					warning(nil, sys->sprint("%s modified since last read\n", name));
				raise "e";
			}
		}
		fd = sys->create(name, OWRITE, 8r664);	# was 666
		if(fd == nil){
			warning(nil, sprint("can't create file %s: %r\n", name));
			raise "e";
		}
		r = stralloc(BUFSIZE);
		s = stralloc(BUFSIZE);
		
		{
			(ok, d) = sys->fstat(fd);
			if(ok>=0 && (d.mode&CHAPPEND) && d.length>big 0){
				warning(nil, sprint("%s not written; file is append only\n", name));
				raise "e";
			}
			for(q = q0; q < q1; q += n){
				n = q1 - q;
				if(n > BUFSIZE)
					n = BUFSIZE;
				f.buf.read(q, r, 0, n);
				ab := array of byte r.s[0:n];
				if(sys->write(fd, ab, len ab) != len ab){
					ab = nil;
					warning(nil, sprint("can't write file %s: %r\n", name));
					raise "e";
				}
				ab = nil;
			}
			if(name == f.name){
				d0 : Dir;
		
				if(q0 != 0 || q1 != f.buf.nc){
					f.mod = TRUE;
					w.dirty = TRUE;
					f.unread = TRUE;
				}
				else{
					(ok, d0) = sys->fstat(fd);	# use old values if we failed
					if (ok >= 0)
						d = d0;
					f.qidpath = d.qid.path;
					f.dev = d.dev;
					f.mtime = d.mtime;
					f.mod = FALSE;
					w.dirty = FALSE;
					f.unread = FALSE;
				}
				for(i=0; i<f.ntext; i++){
					f.text[i].w.putseq = f.seq;
					f.text[i].w.dirty = w.dirty;
				}
				if(w.isdir){
					w.isdir = FALSE;
					w.filemenu = TRUE;
				}
			}
			strfree(s);
			strfree(r);
			s = r = nil;
			name = nil;
			fd = nil;
			w.settag();
		}
		exception{
			* =>
				strfree(s);
				strfree(r);
				s = r = nil;
				fd = nil;
				raise "e";
		}
	}
	exception{
		* =>
			name = nil;
			return;
	}
}

put(et : ref Text, argt : ref Text, arg : string, narg : int)
{
	namer : string;
	name : string;
	w : ref Window;

	if(et==nil || et.w==nil)
		return;
	w = et.w;
	f := w.body.file;
	# all of a file still loading written, not what has come so far
	textm->loadrest(f);
	# a web page, a PDF or an image is not written over with the text
	# it is shown with: its text is written only to a file named
	if(docview->readonly(w) && narg <= 0 && getarg(argt, FALSE, TRUE).t1 == nil){
		what := "a document";
		if(w.doc.v.web)
			what = "a web page";
		warning(nil, sprint("%s is %s: Put /file writes its text\n", f.name, what));
		return;
	}

	name = getname(w.body, argt, arg, narg, TRUE);
	if(name == nil){
		warning(nil, "no file name\n");
		return;
	}
	namer = name;

	# A formatted view (Render through a text formatter) holds the
	# formatted text in the buffer and the raw text aside. Save the raw
	# text, and stay on it: a large file is written in the background
	# from the buffer itself (putfile), so putting the formatted text
	# back after starting the save wrote it to the file.
	if(w.rendermode){
		if(w.contentdata == nil){
			warning(nil, sprint("%s not written: the window shows formatted text\n", name));
			return;
		}
		renderoff(w);
	}

	putfile(f, 0, f.buf.nc, namer);

	# a window showing the file as its document shows what was written
	if(namer == f.name)
		for(i := 0; i < f.ntext; i++)
			if((u := f.text[i].w) != nil && docview->shown(u) && !docview->readonly(u))
				docview->refresh(u);

	name = nil;
}

dump(argt : ref Text, isdump : int, arg : string, narg : int)
{
	name : string;

	if(narg)
		name = arg;
	else
		(nil, name) = getbytearg(argt, FALSE, TRUE);
	if(isdump)
		row.dump(name);
	else {
		if (!row.qlock.locked())
			error("row not locked in dump()");
		row.loadx(name, FALSE);
	}
	name = nil;
}

cut(et : ref Text, t : ref Text, dosnarf : int, docut : int)
{
	q0, q1, n, locked, c : int;
	r : ref Astring;

	# use current window if snarfing and its selection is non-null 
	if(et!=t && dosnarf && et.w!=nil){
		if(et.w.body.q1>et.w.body.q0){
			t = et.w.body;
			t.file.mark();	# seq has been incremented by execute
		}
		else if(et.w.tag.q1>et.w.tag.q0)
			t = et.w.tag;
	}
	if(t == nil)
		return;
	locked = FALSE;
	if(t.w!=nil && et.w!=t.w){
		locked = TRUE;
		c = 'M';
		if(et.w != nil)
			c = et.w.owner;
		t.w.lock(c);
	}
	if(t.q0 == t.q1){
		if(locked)
			t.w.unlock();
		return;
	}
	if(dosnarf){
		q0 = t.q0;
		q1 = t.q1;
		snarfbuf.delete(0, snarfbuf.nc);
		r = stralloc(BUFSIZE);
		while(q0 < q1){
			n = q1 - q0;
			if(n > BUFSIZE)
				n = BUFSIZE;
			t.file.buf.read(q0, r, 0, n);
			snarfbuf.insert(snarfbuf.nc, r.s, n);
			q0 += n;
		}
		strfree(r);
		r = nil;
		xenith->putsnarf();
	}
	if(docut){
		t.delete(t.q0, t.q1, TRUE);
		t.setselect(t.q0, t.q0);
		if(t.w != nil){
			scrl->scrdraw(t);
			t.w.settag();
		}
	}else if(dosnarf)	# Snarf command 
		dat->argtext = t;
	if(locked)
		t.w.unlock();
}

paste(et : ref Text, t : ref Text, selectall : int, tobody: int)
{
	c : int;
	q, q0, q1, n : int;
	r : ref Astring;

	# if(tobody), use body of executing window  (Paste or Send command)
	if(tobody && et!=nil && et.w!=nil){
		t = et.w.body;
		t.file.mark();	# seq has been incremented by execute
	}
	if(t == nil)
		return;

	xenith->getsnarf();
	if(t==nil || snarfbuf.nc==0)
		return;
	if(t.w!=nil && et.w!=t.w){
		c = 'M';
		if(et.w != nil)
			c = et.w.owner;
		t.w.lock(c);
	}
	cut(t, t, FALSE, TRUE);
	q = 0;
	q0 = t.q0;
	q1 = t.q0+snarfbuf.nc;
	r = stralloc(BUFSIZE);
	while(q0 < q1){
		n = q1 - q0;
		if(n > BUFSIZE)
			n = BUFSIZE;
		if(r == nil)
			r = stralloc(n);
		snarfbuf.read(q, r, 0, n);
		t.insert(q0, r.s, n, TRUE, 0);
		q += n;
		q0 += n;
	}
	strfree(r);
	r = nil;
	if(selectall)
		t.setselect(t.q0, q1);
	else
		t.setselect(q1, q1);
	if(t.w != nil){
		scrl->scrdraw(t);
		t.w.settag();
	}
	if(t.w!=nil && et.w!=t.w)
		t.w.unlock();
}

look(et : ref Text, t : ref Text, argt : ref Text, arg : string, narg : int)
{
	r : string;
	s : ref Astring;
	n : int;

	if(et != nil && et.w != nil){
		t = et.w.body;
		et.w.commit(t);	# Look in the tag: the body's typing is in its file
		if(narg > 0){
			lookx->search(t, arg, narg);
			return;
		}
		(nil, r, n) = getarg(argt, FALSE, FALSE);
		if(r == nil){
			n = t.q1-t.q0;
			s = stralloc(n);
			t.file.buf.read(t.q0, s, 0, n);
			r = s.s;
		}
		lookx->search(t, r, n);
		r = nil;
	}
}

send(et : ref Text, t : ref Text)
{
	if(et.w==nil)
		return;
	t = et.w.body;
	if(t.q0 != t.q1)
		cut(t, t, TRUE, FALSE);
	t.setselect(t.file.buf.nc, t.file.buf.nc);
	paste(t, t, TRUE, TRUE);
	if(t.readc(t.file.buf.nc-1) != '\n'){
		t.insert(t.file.buf.nc, "\n", 1, TRUE, 0);
		t.setselect(t.file.buf.nc, t.file.buf.nc);
	}
}

edit(et: ref Text, argt: ref Text, arg: string, narg: int)
{
	r: string;
	leng: int;

	if(et == nil)
		return;
	(nil, r, leng) = getarg(argt, FALSE, TRUE);
	seq++;
	if(r != nil){
		editm->editcmd(et, r, leng);
		r = nil;
	}else
		editm->editcmd(et, arg, narg);
}

exitx()
{
	if(row.clean(TRUE))
		xenith->xenithexit(nil);
}

putall()
{
	i, j, e : int;
	w : ref Window;
	c : ref Column;
	a : string;

	for(i=0; i<row.ncol; i++){
		c = row.col[i];
		for(j=0; j<c.nw; j++){
			w = c.w[j];
			if(w.isscratch || w.isdir || len w.body.file.name==0)
				continue;
			if(w.nopen[QWevent] > byte 0)
				continue;
			a = w.body.file.name;
			e = utils->access(a);
			if(w.body.file.mod || w.body.ncache)
				if(e < 0)
					warning(nil, sprint("no auto-Put of %s: %r\n", a));
				else{
					w.commit(w.body);
					put(w.body, nil, nil, 0);
				}
			a = nil;
		}
	}
}

# Back, Fwd, Reload and Stop: a browser window's (Window.browse)
webx(et : ref Text, which : int)
{
	if(et==nil || et.w==nil)
		return;
	cmd := array[] of {"Back", "Fwd", "Reload", "Stop"};
	if(which < 0 || which >= len cmd)
		return;
	(isdoc, err) := docview->command(et.w, cmd[which], nil);
	if(!isdoc)
		err = "not a web page";
	if(err != nil)
		warning(nil, sprint("%s: %s\n", cmd[which], err));
}

renderx(et : ref Text, nil : ref Text)
{
	if(et==nil || et.w==nil)
		return;
	w := et.w;
	if(w.rendermode == 0)
		renderon(w);
	else
		renderoff(w);
}

# Live: a source document set again as its text is edited, or not
# (docview(2)): the window's own, or those of the windows showing its
# file; none, and a window opened below showing it, live
livex(et : ref Text)
{
	if(et==nil || et.w==nil)
		return;
	w := et.w;
	if(docview->live(w, -1) > 0)
		return;
	if(docview->shown(w)){
		warning(nil, "Live: not a source document\n");
		return;
	}
	k := docview->kind(w.body.file.name);
	if(k == nil || k.class != Docreg->Source){
		warning(nil, sprint("Live: %s: not a source document\n", w.body.file.name));
		return;
	}
	nw := w.col.add(nil, w, -1);
	nw.lock1(w.owner);
	if((err := docview->render(nw)) != nil){
		warning(nil, sprint("Live: %s\n", err));
		return;
	}
	docview->live(nw, 1);
	nw.settag();
}

renderon(w : ref Window)
{
	# a document (a page browsed, a PDF, an image, Markdown, HTML,
	# Mermaid) shown, or shown again (docview(2))
	if(w.doc != nil || docview->kind(w.body.file.name) != nil){
		if((err := docview->render(w)) != nil)
			warning(nil, sprint("Render: %s\n", err));
		w.settag();
		return;
	}

	# Load format module on first use
	if(formatmod == nil){
		formatmod = load Format Format->PATH;
		if(formatmod != nil)
			formatmod->init();
	}
	if(formatmod == nil){
		warning(nil, "can't load format module\n");
		return;
	}

	# Find formatter for this file type
	(formatter, err) := formatmod->find(w.body.file.name);
	if(formatter == nil){
		warning(nil, sprint("Render: %s\n", err));
		return;
	}

	# Read all body text
	nc := w.body.file.buf.nc;
	if(nc == 0)
		return;
	r := stralloc(nc);
	w.body.file.buf.read(0, r, 0, nc);
	rawstr := r.s[0:nc];
	strfree(r);
	r = nil;

	# Store raw bytes for 9P and restore
	w.contentdata = array of byte rawstr;

	# Compute character width from body frame
	charwidth := 80;
	fw := graph->strwidth(w.body.frame.font, "0");
	if(fw > 0){
		dx := w.body.frame.r.max.x - w.body.frame.r.min.x;
		if(dx > 0)
			charwidth = dx / fw;
	}
	if(charwidth < 20)
		charwidth = 20;

	# Format
	formatted := formatter->format(rawstr, charwidth);
	rawstr = nil;

	# Replace body with formatted text, suppressing undo
	savemod := w.body.file.mod;
	w.nomark = 1;
	w.body.delete(0, w.body.file.buf.nc, TRUE);
	w.body.insert(0, formatted, len formatted, TRUE, 0);
	w.body.file.mod = savemod;
	w.nomark = 0;
	w.rendermode = 1;

	# Show top
	w.body.setselect(0, 0);
	w.body.show(0, 0);
	scrl->scrdraw(w.body);
	w.settag();
}

renderoff(w : ref Window)
{
	if(w.doc != nil){
		if(docview->shown(w))
			docview->render(w);
		return;
	}
	if(w.contentdata == nil)
		return;

	rawstr := string w.contentdata;

	# Replace body with raw text, suppressing undo
	savemod := w.body.file.mod;
	w.nomark = 1;
	w.body.delete(0, w.body.file.buf.nc, TRUE);
	w.body.insert(0, rawstr, len rawstr, TRUE, 0);
	w.body.file.mod = savemod;
	w.nomark = 0;
	w.rendermode = 0;
	w.contentdata = nil;
	rawstr = nil;

	# Show top
	w.body.setselect(0, 0);
	w.body.show(0, 0);
	scrl->scrdraw(w.body);
	w.settag();
}

# name's extension, lower case

id(et : ref Text)
{
	if(et != nil && et.w != nil)
		warning(nil, sprint("/mnt/xenith/%d/\n", et.w.id));
}

limbo(et: ref Text)
{
	s := getname(et.w.body, nil, nil, 0, 0);
	if(s == nil)
		return;
	for(l := len s; l > 0 && s[--l] != '/'; )
		;
	if(s[l] == '/')
		s = s[l+1: ];
	s = "limbo -gw " + s;
	(dir, n) := dirname(et, nil, 0);
	if(n==1 && dir[0]=='.'){	# sigh 
		dir = nil;
		n = 0;
	}
	spawn run(nil, s, dir, n, TRUE, nil, nil, FALSE);
}

local(et : ref Text, argt : ref Text, arg : string)
{
	a, aa : string;
	dir : string;
	n : int;

	(aa, a) = getbytearg(argt, TRUE, TRUE);

	(dir, n) = dirname(et, nil, 0);
	if(n==1 && dir[0]=='.'){	# sigh 
		dir = nil;
		n = 0;
	}
	spawn run(nil, arg, dir, n, FALSE, aa, a, FALSE);
}

kill(argt : ref Text, arg : string, narg : int)
{
	a, cmd, r : string;
	na : int;

	(nil, r, na) = getarg(argt, FALSE, FALSE);
	if(r != nil)
		kill(nil, r, na);
	# loop condition: *arg is not a blank 
	cmds : list of string;
	for(;;){
		(a, na) = findbl(arg, narg);
		if(a == arg)
			break;
		cmd = arg[0:narg-na];
		cmds = cmd :: cmds;
		(arg, narg) = skipbl(a, na);
	}
	if(cmds != nil)
		spawn sendkills(utils->reverse(cmds));
}

# The names to kill sent to waittask by a proc of their own: sent with
# the row held, more than ckill holds waited for waittask, which waited
# for the row
sendkills(cmds : list of string)
{
	for(; cmds != nil; cmds = tl cmds)
		dat->ckill <-= hd cmds;
}

lineno(et : ref Text)
{
	n : int;

	if (et == nil || et.w == nil || (et = et.w.body) == nil)
		return;
	q0 := et.q0;
	q1 := et.q1;
	if (q0 < 0 || q1 < 0 || q0 > q1)
		return;
	ln0 := 1;
	ln1 := 1;
	rp := stralloc(BUFSIZE);
	nc := et.file.buf.nc;
	if (q0 >= nc)
		q0 = nc-1;
	if (q1 >= nc)
		q1 = nc-1;
	for (q := 0; q < q1; ) {
		if (q+BUFSIZE > nc)
			n = nc-q;
		else
			n = BUFSIZE;
		et.file.buf.read(q, rp, 0, n);
		for (i := 0; i < n && q < q1; i++) {
			if (rp.s[i] == '\n') {
				if (q < q0)
					ln0++;
				if (q < q1-1)
					ln1++;
			}
			q++;
		}
	}
	rp = nil;
	if (et.file.name != nil)
		file := et.file.name + ":";
	else
		file = nil;
	if (ln0 == ln1)
		warning(nil, sprint("%s%d\n", file, ln0));
	else
		warning(nil, sprint("%s%d,%d\n", file, ln0, ln1));
}

fontx(et : ref Text, t : ref Text, argt : ref Text, arg : string, narg : int)
{
	a, r, flag, file : string;
	na, nf : int;
	aa : string;
	newfont : ref Reffont;
	dp : ref Dat->Dirlist;
	i, fix : int;

	if(et==nil || et.w==nil)
		return;
	t = et.w.body;
	flag = nil;
	file = nil;
	# loop condition: *arg is not a blank 
	nf = 0;
	for(;;){
		(a, na) = findbl(arg, narg);
		if(a == arg)
			break;
		r = arg[0:narg-na];
		if(r == "fix" || r == "var"){
			flag = nil;
			flag = r;
		}else{
			file = r;
			nf = narg-na;
		}
		(arg, narg) = skipbl(a, na);
	}
	(nil, r, na) = getarg(argt, FALSE, TRUE);
	if(r != nil)
		if(r == "fix" || r == "var"){
			flag = nil;
			flag = r;
		}else{
			file = r;
			nf = na;
		}
	fix = 1;
	if(flag != nil)
		fix = flag == "fix";
	else if(file == nil){
		newfont = Reffont.get(FALSE, FALSE, FALSE, nil);
		if(newfont != nil)
			fix = newfont.f.name == t.frame.font.name;
	}
	if(file != nil){
		aa = file[0:nf];
		newfont = Reffont.get(fix, flag!=nil, FALSE, aa);
		aa = nil;
	}else
		newfont = Reffont.get(fix, FALSE, FALSE, nil);
	if(newfont != nil){
		graph->draw(gui->mainwin, t.w.r, xenith->textcols[Framem->BACK], nil, (0, 0));
		t.reffont.close();
		t.reffont = newfont;
		t.frame.font = newfont.f;
		framem->frinittick(t.frame);	# the tick is the font's height
		if(t.w.isdir){
			t.all.min.x++;	# force recolumnation; disgusting! 
			for(i=0; i<t.w.ndl; i++){
				dp = t.w.dlp[i];
				aa = dp.r;
				dp.wid = graph->strwidth(newfont.f, aa);
				aa = nil;
			}
		}
		# avoid shrinking of window due to quantization 
		t.w.col.grow(t.w, -1, 1);
	}
	file = nil;
	flag = nil;
}

# Theme [name]: that theme, or the next one (xenith->themecmd)
themex(argt : ref Text, arg : string, narg : int)
{
	name : string;
	(a, na) := findbl(arg, narg);
	if(a != arg)
		name = arg[0:narg-na];
	else
		(nil, name, nil) = getarg(argt, FALSE, TRUE);
	xenith->themecmd(name);
}

incl(et : ref Text, argt : ref Text, arg : string, narg : int)
{
	a, r : string;
	w : ref Window;
	na, n, leng : int;

	if(et==nil || et.w==nil)
		return;
	w = et.w;
	n = 0;
	(nil, r, leng) = getarg(argt, FALSE, TRUE);
	if(r != nil){
		n++;
		w.addincl(r, leng);
	}
	# loop condition: *arg is not a blank 
	for(;;){
		(a, na) = findbl(arg, narg);
		if(a == arg)
			break;
		r = arg[0:narg-na];
		n++;
		w.addincl(r, narg-na);
		(arg, narg) = skipbl(a, na);
	}
	if(n==0 && w.nincl){
		for(n=w.nincl; --n>=0; )
			warning(nil, sprint("%s ", w.incl[n]));
		warning(nil, "\n");
	}
}

IGlobal, IError, Ion, Ioff: con (iota-2);

indentval (s : string, n: int) : int
{
	if (n < 2)
		return IError;
	if (strncmp(s, "ON", n) == 0){
		dat->globalautoindent = TRUE;
		warning(nil, "Indent ON\n");
		return IGlobal;
	}
	if (strncmp(s, "OFF", n) == 0){
		dat->globalautoindent = FALSE;
		warning(nil, "Indent OFF\n");
		return IGlobal;
	}
	return strncmp(s, "on", n) == 0;
}

indent(et : ref Text, argt : ref Text, arg : string, narg : int)
{
	a, r : string;
	w : ref Window;
	na, leng, autoindent : int;

	w = nil;
	if(et!=nil && et.w!=nil)
		w = et.w;
	autoindent = IError;
	(nil, r, leng) = getarg(argt, FALSE, TRUE);

	if(r!=nil && leng>0)
		autoindent = indentval(r, leng);
	else{
		(a, na) = findbl(arg, narg);
		if(a != arg)
			autoindent = indentval(arg, narg-na);
	}
	if(autoindent == IGlobal)
		allwindows(Edit->FIXINDENT, nil);
	else if(w!=nil && autoindent>=0)
		w.autoindent = autoindent;
}


# Wrap: this window's lines by word or anywhere, as Indent's on and off:
#	Wrap		the other way from how it wraps now
#	Wrap word	between words (and inside one wider than the window)
#	Wrap char	anywhere, as Acme does
#	Wrap WORD	every window and new ones by word
#	Wrap CHAR	every window and new ones anywhere
wrap(et : ref Text, argt : ref Text, arg : string, narg : int)
{
	r : string;
	leng, na : int;
	a : string;

	w : ref Window;
	if(et!=nil && et.w!=nil)
		w = et.w;
	(nil, r, leng) = getarg(argt, FALSE, TRUE);
	if(r == nil || leng == 0){
		(a, na) = findbl(arg, narg);
		if(a != arg)
			(r, leng) = (arg[0:narg-na], narg-na);
	}
	if(r != nil)
		r = r[0:leng];
	case r {
	"" =>
		if(w != nil)
			w.setwrap(!w.body.frame.wrapword);
	"word" or "char" =>
		if(w != nil)
			w.setwrap(r == "word");
	"WORD" or "CHAR" =>
		dat->globalwrapword = r == "WORD";
		warning(nil, "Wrap " + r + "\n");
		allwindows(Edit->FIXWRAP, nil);
	* =>
		warning(nil, "Wrap: word, char, WORD or CHAR\n");
	}
}

tab(et : ref Text, argt : ref Text, arg : string, narg : int)
{
	a, r, p : string;
	w : ref Window;
	na, leng, tab : int;

	if(et==nil || et.w==nil)
		return;
	w = et.w;
	(nil, r, leng) = getarg(argt, FALSE, TRUE);
	tab = 0;
	if(r!=nil && leng>0){
		p = r[0:leng];
		if('0'<=p[0] && p[0]<='9')
			tab = int p;
		p = nil;
	}else{
		(a, na) = findbl(arg, narg);
		if(a != arg){
			p = arg[0:narg-na];
			if('0'<=p[0] && p[0]<='9')
				tab = int p;
			p = nil;
		}
	}
	if(tab > 0){
		if(w.body.tabstop != tab){
			w.body.tabstop = tab;
			w.reshape(w.r, TRUE, TRUE);
		}
	}else
		warning(nil, sys->sprint("%s: Tab %d\n", w.body.file.name, w.body.tabstop));
}

alphabet(et: ref Text, argt: ref Text, arg: string, narg: int)
{
	r: string;
	leng: int;

	if(et == nil)
		return;
	(nil, r, leng) = getarg(argt, FALSE, FALSE);
	if(r != nil)
		setalphabet(r[0:leng]);
	else
		setalphabet(arg[0:narg]);
}

runfeed(p : array of ref Sys->FD, c : chan of int)
{
	n : int;
	buf : array of byte;
	s : string;

	sys->pctl(Sys->FORKFD, nil);
	sys->dup(p[0].fd, 0);
	p[0] = nil;
	sys->pctl(Sys->NEWFD, 0 :: nil);
	c <-= 1;
	# p[1] = nil;
	buf = array[256] of byte;
	for(;;){
		if((n = sys->read(sys->fildes(0), buf, 256)) <= 0)
			break;
		s = string buf[0:n];
		dat->cerr <-= s;
		s = nil;
	}
	buf = nil;
	exit;
}

run(win : ref Window, s : string, rdir : string, ndir : int, newns : int, argaddr : string, arg : string, iseditcmd: int)
{
	c : ref Dat->Command;
	name, dir : string;
	e, t : int;
	av : list of string;
	r : int;
	incl : array of string;
	inarg, i, nincl : int;
	tfd : ref Sys->FD;
	p : array of ref Sys->FD;
	pc : chan of int;
	winid : int;

	c = ref Dat->Command;
	t = 0;
	while(t < len s && (s[t]==' ' || s[t]=='\n' || s[t]=='\t'))
		t++;
	for(e=t; e < len s; e++)
		if(s[e]==' ' || s[e]=='\n' || s[e]=='\t' )
			break;
	name = s[t:e];
	e = utils->strrchr(name, '/');
	if(e >= 0)
		name = name[e+1:];
	name += " ";	# add blank here for ease in waittask 
	c.name = name;
	name = nil;
	pipechar := 0;
	if (t < len s && (s[t] == '<' || s[t] == '|' || s[t] == '>')){
		pipechar = s[t++];
		s = s[t: ];
	}
	c.pid = sys->pctl(0, nil);
	c.iseditcmd = iseditcmd;
	c.text = s;
	dat->ccommand <-= c;
	#
	# must pctl() after communication because rendezvous name
	# space is part of RFNAMEG.
	#
	 
	if(newns){
		wids : string = "";
		filename: string;

		# the window read, and the reference execute took for this let
		# go, with the row held: if the window was deleted meanwhile it
		# is freed here, beside the procs using its file and frames
		row.qlock.lock();
		if(win != nil){
			filename = win.body.file.name;
			wids = string win.id;
			nincl = win.nincl;
			incl = array[nincl] of string;
			for(i=0; i<nincl; i++)
				incl[i] = win.incl[i];
			winid = win.id;
			win.close();
		}else{
			winid = 0;
			nincl = 0;
			incl = nil;
			if(dat->activewin != nil)
				winid = (dat->activewin).id;
		}
		row.qlock.unlock();
		# sys->pctl(Sys->FORKNS|Sys->FORKFD|Sys->NEWPGRP, nil);
		sys->pctl(Sys->FORKNS|Sys->NEWFD|Sys->FORKENV|Sys->NEWPGRP, 0::1::2::fsys->fsyscfd()::nil);
		if(rdir != nil){
			dir = rdir[0:ndir];
			sys->chdir(dir);	# ignore error: probably app. window 
			dir = nil;
		}
		if(filename != nil)
			utils->setenv("%", filename);
		c.md = fsys->fsysmount(rdir, ndir, incl, nincl);
		if(c.md == nil){
			# reported by waittask, which holds the row: warning() here,
			# beside the procs laying out the windows, broke the frames
			# it drew in (with no /mnt/xenith, Xenith died starting)
			dat->cerr <-= sys->sprint("can't mount /mnt/xenith: %r\n");
			exit;
		}
		if(winid > 0 && (pipechar=='|' || pipechar=='>')){
			buf := sys->sprint("/mnt/xenith/%d/rdsel", winid);
			tfd = sys->open(buf, OREAD);
		}
		else
			tfd = sys->open("/dev/null", OREAD);
		if(tfd == nil)
			exit;
		sys->dup(tfd.fd, 0);
		tfd = nil;
		if((winid > 0 || iseditcmd) && (pipechar=='|' || pipechar=='<')){
			buf: string;

			if(iseditcmd){
				if(winid > 0)
					buf = sprint("/mnt/xenith/%d/editout", winid);
				else
 					buf = sprint("/mnt/xenith/editout");
			}
			else
				buf = sys->sprint("/mnt/xenith/%d/wrsel", winid);
			tfd = sys->open(buf, OWRITE);
		}
		else
			tfd = sys->open("/dev/cons", OWRITE);
		if(tfd == nil)
			exit;
		sys->dup(tfd.fd, 1);
		tfd = nil;
		if(winid > 0 && (pipechar=='|' || pipechar=='<')){
			tfd = sys->open("/dev/cons", OWRITE);
			if(tfd != nil)
				sys->dup(tfd.fd, 2);
		}
		else
			sys->dup(1, 2);
		tfd = nil;
		utils->setenv("xenithwin", wids);
	}else{
		if(win != nil){
			row.qlock.lock();	# as above
			win.close();
			row.qlock.unlock();
		}
		sys->pctl(Sys->FORKFD|Sys->NEWPGRP, nil);
		if(rdir != nil){
			dir = rdir[0:ndir];
			sys->chdir(dir);	# ignore error: probably app. window 
			dir = nil;
		}
		p = array[2] of ref Sys->FD;
		if(sys->pipe(p) < 0){
			# the command fails, not Xenith (error() took it down)
			dat->cerr <-= sys->sprint("can't run %s: no pipe: %r\n", s);
			exit;
		}
		pc = chan of int;
		spawn runfeed(p, pc);
		<-pc;
		pc = nil;
		fsys->fsysclose();
		tfd = sys->open("/dev/null", OREAD);
		sys->dup(tfd.fd, 0);
		tfd = nil;
		sys->dup(p[1].fd, 1);
		sys->dup(1, 2);
		p[0] = p[1] = nil;
	}

	if(argaddr != nil)
		utils->setenv("xenithaddr", argaddr);
	hard := 0;
	if(len s > 512-10)	# may need to print into stack 
		hard = 1;
	else {
		inarg = FALSE;
		for(e=0; e < len s; e++){
			r = s[e];
			if(r==' ' || r=='\t')
				continue;
			if(r < ' ') {
				hard = 1;
				break;
			}
			if(utils->strchr("#;&|^$=`'{}()<>[]*?^~`", r) >= 0) {# did include #
				hard = 1;
				break;
			}
			inarg = TRUE;
		}
		if (!hard) {
			if(!inarg)
				exit;
			av = nil;
			sa := -1;
			for(e=0; e < len s; e++){
				r = s[e];
				if(r==' ' || r=='\t'){
					if (sa >= 0) {
						av = s[sa:e] :: av;
						sa = -1;
					}
					continue;
				}
				if (sa < 0)
					sa = e;
			}
			if (sa >= 0)
				av = s[sa:e] :: av;
			if (arg != nil)
				av = arg :: av;
			av = utils->reverse(av);
			c.av = av;
			err := exec(hd av, av);
			if(err == nil) {
				exit;
			} # else fall through and let the shell have a go
		}
	}

	if(arg != nil){
		# Escape single quotes: replace ' with '\'' (end quote, escaped quote, reopen)
		escaped := "";
		for(qi := 0; qi < len arg; qi++){
			if(arg[qi] == '\'')
				escaped += "'\\''";
			else
				escaped[len escaped] = arg[qi];
		}
		s = sprint("%s '%s'", s, escaped);
		c.text = s;
	}
	av = nil;
	av = s :: av;
	av = "-n" :: "-c" :: av;
	av = "/dis/sh" :: av;
	err := exec(hd av, av);
	if(err != nil)
		sys->fprint(sys->fildes(2), "%s: %s\n", hd av, err);
		
#	dat->cwait <-= string c.pid + " \"Exec\":";
	exit;
}

# Nasty bug causes
# Edit ,|nonexistentcommand
# (or ,> or ,<) to lock up xenith.  Easy fix.  Add these two lines
# to the failure case of runwaittask():
#
# /sys/src/cmd/xenith/exec.c:1287 a exec.c:1288,1289
# else{
# if(c->iseditcmd)
# sendul(cedit, 0);
# free(c->name);
# free(c->text);
# free(c);
# }


