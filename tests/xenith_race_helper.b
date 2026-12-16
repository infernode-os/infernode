implement XenithRaceHelper;

#
# The Limbo half of tests/host/xenith_race_test.sh: run inside a
# headless Xenith (xenith_inside.sh), where /mnt/xenith is. Each check
# drives Xenith through its files, as a client and its user do at once,
# at a place it once froze or exited; each runs on a proc of its own
# under a deadline, as a check that froze Xenith never returns. Prints
# PASS and FAIL lines and, when all pass, ALL PASS.
#

include "sys.m";
	sys: Sys;
include "draw.m";

XenithRaceHelper: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

X: con "/mnt/xenith";

failed := 0;

only: list of string;

init(nil: ref Draw->Context, args: list of string)
{
	if(args != nil)
		only = tl args;	# the checks named, by their functions' names
	sys = load Sys Sys->PATH;
	if(sys->open(X+"/index", Sys->OREAD) == nil){
		sys->print("SKIP: Xenith not mounted at %s\n", X);
		return;
	}
	# first, with the screen to themselves: they click where a window
	# taking the whole column is on an 800x600 screen with one column
	check("scrollthenlook", "a scroll bar's B3 ends when let go: the next B3 looks", scrollthenlook);
	check("typingthenget", "a client's get while the body holds typing", typingthenget);
	check("searchwrap", "a search from the end of the file comes round to it", searchwrap);
	check("putloading", "Put of a file still loading writes all of it", putloading);
	check("editloading", "an edit while a file loads goes where it was made", editloading);
	check("ctllock", "ctl unlock and a second lock are refused, not waited for", ctllock);
	check("ctldel", "ctl del then more commands in one write", ctldel);
	check("editxpipe", "Edit X with a pipe command locks each file it runs in", editxpipe);
	check("hidden", "text reaching a window hidden by one filling its column", hidden);
	check("putchange", "a change made while a large file is written by Put leaves it unsaved", putchange);
	check("xloopchange", "a window changed while a later one's pipe command in Edit X runs is kept", xloopchange);
	check("editcmdloading", "an Edit run while a file loads works on all of it", editcmdloading);
	check("putonechar", "Put with a name one character long from a window with no name", putonechar);
	check("redostale", "a change by a client with nomark set after an undo empties the redo list", redostale);
	check("pipeshort", "a window's text changed while an Edit pipe command runs on it is kept", pipeshort);
	check("streamget", "a file that never ends (a pipe, a theme's event file) opened", streamget);
	check("streamlook", "a file that never ends looked at (B3) from a window", streamlook);
	check("streamfull", "a file that never ends holding a line before it is opened", streamfull);
	check("streamput", "Put to a file whose writes are never answered", streamput);
	check("streamedit", "Edit r, e and w on files that never end or never answer", streamedit);
	check("streamtyping", "typing into a window while its file still comes, then undo", streamtyping);
	check("docsqueezed", "a document's window squeezed to its tag by one filling the column", docsqueezed);
	check("barname", "a window whose name has a bar in it keeps its tag", barname);
	check("fifoopen", "a host FIFO, whose open waits for a writer, opened and Put to", fifoopen);
	if(failed)
		raise "fail:tests failed";
	sys->print("ALL PASS\n");
}

# run f under a deadline; a check that does not return has frozen
# Xenith, and nothing after it can be checked
check(fname, name: string, f: ref fn(): string)
{
	if(only != nil){
		for(l := only; l != nil; l = tl l)
			if(hd l == fname)
				break;
		if(l == nil)
			return;
	}
	c := chan of string;
	spawn run(f, c);
	t := chan of int;
	spawn timer(t, 20000);
	alt{
	err := <-c =>
		if(err != nil){
			sys->print("FAIL: %s: %s\n", name, err);
			failed = 1;
		}else if(!alive())
			fail(name+": Xenith stopped answering after it");
		else
			sys->print("PASS: %s\n", name);
	<-t =>
		fail(name+": did not return (Xenith frozen)");
	}
}

fail(s: string)
{
	sys->print("FAIL: %s\n", s);
	raise "fail:tests failed";
}

run(f: ref fn(): string, c: chan of string)
{
	err: string;
	{
		err = f();
	}
	exception e{
		"*" =>
			err = "exception: " + e;
	}
	c <-= err;
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

# the index read, which needs the row, answered in time (with no
# windows it is empty, and "" is nil)
alive(): int
{
	c := chan of int;
	spawn reader(X+"/index", c);
	t := chan of int;
	spawn timer(t, 5000);
	alt{
	ok := <-c =>
		return ok;
	<-t =>
		return 0;
	}
}

reader(f: string, c: chan of int)
{
	fd := sys->open(f, Sys->OREAD);
	b := array[Sys->ATOMICIO] of byte;
	c <-= fd != nil && sys->read(fd, b, len b) >= 0;
}

readall(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	s := "";
	b := array[Sys->ATOMICIO] of byte;
	while((n := sys->read(fd, b, len b)) > 0)
		s += string b[0:n];
	return s;
}

put(f, s: string): string
{
	fd := sys->open(f, Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("open %s: %r", f);
	b := array of byte s;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("write %s: %r", f);
	return nil;
}

# a new window, named
newwin(name: string): string
{
	fd := sys->open(X+"/new/ctl", Sys->ORDWR);
	if(fd == nil)
		return nil;
	b := array[128] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return nil;
	(nil, l) := sys->tokenize(string b[0:n], " ");
	id := hd l;
	sys->fprint(fd, "name %s\n", name);
	return X+"/"+id;
}

index(s, t: string): int
{
	for(i := 0; i+len t <= len s; i++)
		if(s[i:i+len t] == t)
			return i;
	return -1;
}

ptr(fd: ref Sys->FD, x, y, b: int)
{
	sys->fprint(fd, "m %d %d %d", x, y, b);
	sys->sleep(100);
}

# the window's dot, q0 and q1
dot(w: string): (int, int)
{
	afd := sys->open(w+"/addr", Sys->ORDWR);	# held, so it is not reset
	put(w+"/ctl", "addr=dot\n");
	b := array[64] of byte;
	n := sys->pread(afd, b, len b, big 0);
	if(n <= 0)
		return (-1, -1);
	(nil, l) := sys->tokenize(string b[0:n], " ");
	if(len l < 2)
		return (-1, -1);
	return (int hd l, int hd tl l);
}

seq(n: int): string
{
	s := "";
	for(i := 1; i <= n; i++)
		s += string i + "\n";
	return s;
}

# The scroll bar's scroll went on until its button came up over text,
# and the release always comes with no buttons, which returned before
# it was looked for: it never ended, and the next click of that button
# scrolled the window again rather than doing what it was made for
scrollthenlook(): string
{
	pfd := sys->open("#m/pointer", Sys->OWRITE);
	if(pfd == nil)
		return sys->sprint("#m/pointer: %r");
	w := newwin("/tmp/xrace-scroll");
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/body", seq(400));
	put(w+"/ctl", "clean\n");
	afd := sys->open(w+"/addr", Sys->ORDWR);
	sys->fprint(afd, "#0");
	put(w+"/ctl", "dot=addr\nshow\n");
	afd = nil;
	# the window over the whole column: its tag at y 40, its body
	# from 60, its scroll bar at x 0 to 11
	put(w+"/ctl", "growfull\n");
	sys->sleep(500);
	# B3 in the scroll bar, then a B3 on the body's first line
	ptr(pfd, 5, 300, 0);
	ptr(pfd, 5, 300, 4);
	ptr(pfd, 5, 300, 0);
	ptr(pfd, 25, 69, 0);
	ptr(pfd, 25, 69, 4);
	ptr(pfd, 25, 69, 0);
	sys->sleep(500);
	(q0, q1) := dot(w);
	put(w+"/ctl", "delete\n");
	if(q1 <= q0)
		return sys->sprint("the B3 on the text looked at nothing: dot is %d,%d", q0, q1);
	return nil;
}

# a client's get read the file with typing still held in the body,
# which the load refused by taking Xenith down; the typing is a change
# and the window is not read over
typingthenget(): string
{
	pfd := sys->open("#m/pointer", Sys->OWRITE);
	kfd := sys->open("#c/keyboard", Sys->OWRITE);
	if(pfd == nil || kfd == nil)
		return sys->sprint("pointer or keyboard: %r");
	f := "/tmp/xrace-typed";
	fd := sys->create(f, Sys->OWRITE, 8r666);
	sys->fprint(fd, "one\ntwo\n");
	fd = nil;
	w := newwin(f);
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/ctl", "get\n");
	# over the whole column, its body from y 60; type in it
	put(w+"/ctl", "growfull\n");
	sys->sleep(500);
	ptr(pfd, 60, 100, 0);
	sys->sleep(500);
	sys->fprint(kfd, "xy");
	sys->sleep(500);
	put(w+"/ctl", "get\n");
	sys->sleep(500);
	body := readall(w+"/body");
	put(w+"/ctl", "clean\n");
	put(w+"/ctl", "delete\n");
	if(index(body, "xy") < 0)
		return "the typing was lost: "+body;
	return nil;
}

# B3 on a word in the tag looks for it in the body from the end of dot;
# from the end of the file, with the word's first letter the file's
# last character, the search stepped onto the end, wrapped, and went
# round for ever holding the row
searchwrap(): string
{
	w := newwin("/tmp/xrace-search");
	if(w == nil)
		return sys->sprint("no window: %r");
	# ending with the word's first letter: the search steps onto the end
	if((e := put(w+"/body", "hello w")) != nil)
		return e;
	efd := sys->open(w+"/event", Sys->ORDWR);	# the look comes back to us
	if(efd == nil)
		return sys->sprint("event: %r");
	afd := sys->open(w+"/addr", Sys->ORDWR);
	sys->fprint(afd, "$");
	put(w+"/ctl", "dot=addr\n");
	if((e = put(w+"/tag", " world")) != nil)
		return e;
	tag := readall(w+"/tag");
	q := index(tag, "world");
	if(q < 0)
		return "tag lacks the word: "+tag;
	if(sys->fprint(efd, "Ml%d %d\n", q, q+5) < 0)
		return sys->sprint("event write: %r");
	put(w+"/ctl", "delete\n");
	return nil;
}

bigfile(f: string): int
{
	fd := sys->create(f, Sys->OWRITE, 8r666);
	if(fd == nil)
		return -1;
	line := array of byte "the quick brown fox jumps over the lazy dog, again\n";
	n := 0;
	for(i := 0; i < 8000; i++)
		n += sys->write(fd, line, len line);
	return n;
}

size(f: string): int
{
	(ok, d) := sys->stat(f);
	if(ok < 0)
		return -1;
	return int d.length;
}

# a file over 10K is read in the background; a Put while it came wrote
# what had come so far over the file
putloading(): string
{
	f := "/tmp/xrace-big";
	n := bigfile(f);
	w := newwin(f);
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/ctl", "get\n");
	if((e := put(w+"/ctl", "put\n")) != nil)
		return e;
	sys->sleep(2000);
	if((m := size(f)) != n)
		return sys->sprint("%s is %d bytes after the Put, not %d", f, m, n);
	put(w+"/ctl", "delete\n");
	return nil;
}

# an edit made while the file came moved the place its next part went
editloading(): string
{
	f := "/tmp/xrace-big2";
	n := bigfile(f);
	w := newwin(f);
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/ctl", "get\n");
	afd := sys->open(w+"/addr", Sys->ORDWR);
	sys->fprint(afd, "#0");
	if((e := put(w+"/data", "HEAD\n")) != nil)
		return e;
	afd = nil;
	sys->sleep(2000);
	body := readall(w+"/body");
	whole := string readallb(f);
	if(body != "HEAD\n"+whole)
		return sys->sprint("body is not HEAD then the file, in order (%d characters; the file and HEAD are %d)", len body, n+5);
	put(w+"/ctl", "clean\n");
	put(w+"/ctl", "delete\n");
	return nil;
}

readallb(f: string): array of byte
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	(nil, d) := sys->fstat(fd);
	b := array[int d.length] of byte;
	n := 0;
	while(n < len b && (m := sys->read(fd, b[n:], len b - n)) > 0)
		n += m;
	return b[0:n];
}

# a ctl write is served holding the row: unlock of a lock nobody held
# waited for ever, and a second lock waited for an unlock that needed
# the row
ctllock(): string
{
	w := newwin("/tmp/xrace-lock");
	if(w == nil)
		return sys->sprint("no window: %r");
	if(put(w+"/ctl", "unlock\n") == nil)
		return "unlock without a lock was accepted";
	fd := sys->open(w+"/ctl", Sys->ORDWR);
	if(sys->fprint(fd, "lock\n") < 0)
		return sys->sprint("lock: %r");
	if(put(w+"/ctl", "lock\n") == nil)
		return "a second lock was accepted";
	if(sys->fprint(fd, "unlock\n") < 0)
		return sys->sprint("unlock by its holder: %r");
	fd = nil;
	put(w+"/ctl", "delete\n");
	return nil;
}

# a command after del in the same write ran on the deleted window,
# with no column, and the request died holding the row
ctldel(): string
{
	w := newwin("/tmp/xrace-del");
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/ctl", "clean\ndel\nshow\nclean\n");
	return nil;
}

# X ran its command in each file without locking it; a pipe command
# lets go of the file's lock while it waits, and, never taken, waited
# for ever holding the row
editxpipe(): string
{
	a := newwin("/tmp/xrace-x1");
	b := newwin("/tmp/xrace-x2");
	if(a == nil || b == nil)
		return sys->sprint("no window: %r");
	put(a+"/body", "b\na\n");
	put(b+"/body", "d\nc\n");
	if((e := put(a+"/edit", "X/xrace-x/ ,|sort\n")) != nil)
		return e;
	ab := readall(a+"/body");
	bb := readall(b+"/body");
	if(ab != "a\nb\n" || bb != "c\nd\n")
		return sys->sprint("not sorted: %q %q", ab, bb);
	put(a+"/ctl", "clean\n");
	put(b+"/ctl", "clean\n");
	put(a+"/ctl", "delete\n");
	put(b+"/ctl", "delete\n");
	return nil;
}

# a window grown to fill its column hides the others under it, their
# frames left with no lines but the text they showed: text put before
# it (a command's output, an agent's) was laid out past the frame's
# end, and Xenith exited (endofframe)
hidden(): string
{
	a := newwin("/tmp/xrace-full");
	b := newwin("/tmp/xrace-hidden");
	if(a == nil || b == nil)
		return sys->sprint("no window: %r");
	put(b+"/body", "1\n");	# less than fills its frame
	# a write to the body shows its window again, so a grows first each time
	afd := sys->open(b+"/addr", Sys->ORDWR);	# held, so it is not reset
	for(i := 0; i < 10; i++){
		put(a+"/ctl", "growfull\n");
		sys->fprint(afd, "0");
		if((e := put(b+"/data", "first\n")) != nil)
			return e;
		put(a+"/ctl", "growfull\n");
		if((e = put(b+"/body", "more\nand more\n")) != nil)
			return e;
		put(a+"/ctl", "growfull\n");
		if((e = put(b+"/tag", " Get")) != nil)
			return e;
	}
	afd = nil;
	if(!alive())
		return "Xenith stopped answering";
	put(b+"/ctl", "show\n");
	want := "";
	for(i = 0; i < 10; i++)
		want += "first\n";
	want += "1\n";
	for(i = 0; i < 10; i++)
		want += "more\nand more\n";
	if((got := readall(b+"/body")) != want)
		return sys->sprint("the hidden window holds %d bytes, not %d", len got, len want);
	put(a+"/ctl", "clean\n");
	put(b+"/ctl", "clean\n");
	put(a+"/ctl", "delete\n");
	put(b+"/ctl", "delete\n");
	return nil;
}

# An Edit pipe command lets go of its window while it runs. The text
# changed meanwhile, the command's output was put in where the text had
# been: the change and the output were both lost
pipeshort(): string
{
	w := newwin("/tmp/xrace-pipe");
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/body", seq(50));
	c := chan of string;
	spawn putc(w+"/edit", ",|sleep 3; echo piped", c);
	sys->sleep(1000);
	afd := sys->open(w+"/addr", Sys->ORDWR);	# held, so it is not reset
	sys->fprint(afd, ",");
	if((e := put(w+"/data", "x\n")) != nil)
		return e;
	afd = nil;
	if((e = <-c) != nil)
		return "the Edit: "+e;
	if(!alive())
		return "Xenith stopped answering";
	# the change made meanwhile kept (the Edit refused, said so)
	got := readall(w+"/body");
	put(w+"/ctl", "clean\n");
	put(w+"/ctl", "delete\n");
	if(got != "x\n")
		return sys->sprint("the text after is %q, not the one written while the command ran", got);
	return nil;
}

putc(f, s: string, c: chan of string)
{
	c <-= put(f, s);
}

# Put writes a large file in the background, of the text as it was. A
# change made meanwhile by a client with nomark set left the undo
# sequence as it was, and the window was shown saved when it was not
putchange(): string
{
	w := newwin("/tmp/xrace-putchange");
	if(w == nil)
		return sys->sprint("no window: %r");
	line := "";
	for(i := 0; i < 64; i++)
		line += "0123456789abcdef";
	line += "\n";
	fd := sys->open(w+"/body", Sys->OWRITE);
	for(i = 0; i < 4096; i++)	# 4MB
		sys->fprint(fd, "%s", line);
	fd = nil;
	put(w+"/ctl", "nomark\n");
	if((e := put(w+"/ctl", "put\n")) != nil)
		return "put: "+e;
	if((e = put(w+"/body", "after\n")) != nil)
		return e;
	for(i = 0; i < 100; i++){	# the save done
		sys->sleep(100);
		if(index(readall(w+"/tag"), " Put ") < 0 && i > 5)
			break;
	}
	sys->sleep(500);
	(nil, l) := sys->tokenize(readall(w+"/ctl"), " ");
	dirty := "";
	if(len l >= 5)
		dirty = hd tl tl tl tl l;
	put(w+"/ctl", "clean\n");
	put(w+"/ctl", "delete\n");
	sys->remove("/tmp/xrace-putchange");
	if(dirty != "1")
		return sys->sprint("the window is shown saved (dirty %q) with a change made while it was written", dirty);
	return nil;
}

# Edit X makes its changes to every file at the end, and lets go of the
# row for each file's pipe command. A file already done, changed while a
# later one's command ran, had its Edit changes made where the text no
# longer was: the change made and the Edit's both lost
xloopchange(): string
{
	a := newwin("/tmp/xrace-xloop1");
	b := newwin("/tmp/xrace-xloop2");
	if(a == nil || b == nil)
		return sys->sprint("no window: %r");
	put(a+"/body", seq(30));
	put(b+"/body", seq(30));
	c := chan of string;
	spawn putc(a+"/edit", "X/xrace-xloop/ ,|sleep 2; echo piped", c);
	sys->sleep(3000);	# the first window's command done, the second's running
	afd := sys->open(a+"/addr", Sys->ORDWR);	# held, so it is not reset
	sys->fprint(afd, ",");
	if((e := put(a+"/data", "x\n")) != nil)
		return e;
	afd = nil;
	if((e = <-c) != nil)
		return "the Edit: "+e;
	got := readall(a+"/body");
	gotb := readall(b+"/body");
	put(a+"/ctl", "clean\n");
	put(b+"/ctl", "clean\n");
	put(a+"/ctl", "delete\n");
	put(b+"/ctl", "delete\n");
	if(got != "x\n")
		return sys->sprint("the window changed meanwhile holds %q", got);
	# the other's command's output made, or, if the window changed was
	# the one whose command ran (the Edit refused), its text as it was
	if(gotb != "piped\n" && gotb != seq(30))
		return sys->sprint("the other window holds %q", gotb);
	return nil;
}

# A client holding the data file open with nomark set (as win does)
# changes the text without marking it, and marking was what emptied the
# redo list: an Undo, then the client's change, then Redo replayed the
# undone change where the text no longer was (an internal error; undo
# history dropped since)
redostale(): string
{
	w := newwin("/tmp/xrace-redo");
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/body", "AAAA\n");
	put(w+"/body", "BBBB\n");
	dfd := sys->open(w+"/data", Sys->OWRITE);	# held, as win holds it
	if(dfd == nil)
		return sys->sprint("data: %r");
	put(w+"/ctl", "nomark\n");
	# the user's Undo, as a click on it in the tag (an Edit's u, through
	# the edit file, turns nomark off as the file closes). Opening data
	# marked the file with nothing changed: the first Undo goes back past
	# that mark, the second undoes BBBB
	put(w+"/tag", " Undo");	# a tag write marks nothing
	efd := sys->open(w+"/event", Sys->ORDWR);
	if(efd == nil)
		return sys->sprint("event: %r");
	for(i := 0; i < 2; i++){
		tag := readall(w+"/tag");
		q := index(tag, "Undo");
		if(q < 0)
			return sys->sprint("no Undo in the tag %q", tag);
		sys->fprint(efd, "Mx%d %d\n", q, q+4);	# x: the tag
		sys->sleep(300);
	}
	efd = nil;
	if((t := readall(w+"/body")) != "AAAA\n")
		return sys->sprint("after the undo the text is %q", t);
	afd := sys->open(w+"/addr", Sys->ORDWR);	# held, so it is not reset
	sys->fprint(afd, ",");
	b := array of byte "x\n";
	if(sys->write(dfd, b, len b) != len b)
		return sys->sprint("data write: %r");
	afd = nil;
	dfd = nil;
	if((e := put(w+"/edit", "u-1\n")) != nil)
		return "redo: "+e;
	if(!alive())
		return "Xenith stopped answering";
	got := readall(w+"/body");
	errs := readall(X+"/"+errorsid()+"/body");
	put(w+"/ctl", "clean\n");
	put(w+"/ctl", "delete\n");
	if(got != "x\n")
		return sys->sprint("after redo the text is %q", got);
	if(index(errs, "undo history") >= 0)
		return "the undo history was dropped: the redo list was stale";
	return nil;
}

# the +Errors window's id, "" if none
errorsid(): string
{
	(nil, l) := sys->tokenize(readall(X+"/index"), "\n");
	for(; l != nil; l = tl l)
		if(index(hd l, "+Errors") >= 0){
			(nil, f) := sys->tokenize(hd l, " \t");
			return hd f;
		}
	return "";
}

# An Edit's commands ran on what of a file still loading had come: $a
# put its text in the middle, and ,d left the rest
editcmdloading(): string
{
	f := "/tmp/xrace-big3";
	n := bigfile(f);
	w := newwin(f);
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/ctl", "get\n");
	if((e := put(w+"/edit", "$a/END/")) != nil)
		return e;
	sys->sleep(2000);
	body := readall(w+"/body");
	whole := string readallb(f);
	put(w+"/ctl", "clean\n");
	put(w+"/ctl", "delete\n");
	if(body != whole+"END")
		return sys->sprint("body is not the file then END (%d characters; they are %d): %s", len body, n+3, readall(X+"/"+errorsid()+"/body"));
	return nil;
}

# Put x in the tag of a window with no name: the name made from the
# argument looked at the first character of the window's directory,
# and there was none (a nil dereference in the mouse task)
putonechar(): string
{
	fd := sys->open(X+"/new/ctl", Sys->ORDWR);
	if(fd == nil)
		return sys->sprint("new: %r");
	b := array[128] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return "new: no ctl";
	(nil, l) := sys->tokenize(string b[0:n], " ");
	w := X+"/"+hd l;
	put(w+"/body", "one character\n");
	put(w+"/tag", " Put x");
	efd := sys->open(w+"/event", Sys->ORDWR);
	if(efd == nil)
		return sys->sprint("event: %r");
	tag := readall(w+"/tag");
	q := index(tag, "Put x");
	sys->fprint(efd, "Mx%d %d\n", q, q+5);	# x: the tag
	sys->sleep(1000);
	efd = nil;
	if(!alive())
		return "Xenith stopped answering";
	errs := readall(X+"/"+errorsid()+"/body");
	put(w+"/ctl", "clean\n");
	put(w+"/ctl", "delete\n");
	fd = nil;
	sys->remove("/x");	# Xenith's directory is the root here
	if(index(errs, "nil") >= 0)
		return "the Put raised an exception: "+errs;
	return nil;
}

# A file that never ends: the pipe xenith_race_test.sh binds at
# /n/client before Xenith starts, Xenith reading data1 and this writing
# data, held open so the pipe never hangs up. Its stat gives no size,
# as a theme's event file's (a stream whose reads answer at the next
# switch) does; Xenith read such a file to its end on its own thread,
# and opening /lib/lucifer/theme/event froze it for good.
PIPE: con "/n/client";

# A line that arrives after the open is shown, and Del comes back and
# takes the window's reader with it, so the pipe hangs up. With read,
# the window's text is read and edited first: a client working on a
# loading window has the rest of its file read in first, and a file
# that never ends has none, so what came is kept and the load ends.
streamwin(w: string, wfd: ref Sys->FD, read: int): string
{
	if(sys->fprint(wfd, "first line\n") < 0)
		return sys->sprint("write %s/data: %r", PIPE);
	sys->sleep(1000);
	if(!alive())
		return "Xenith stopped answering with the file open";
	if(read){
		body := readall(w+"/body");
		if(index(body, "first line") < 0)
			return sys->sprint("the line written is not in the window: %q", body);
		if((e := put(w+"/edit", "$a/END/")) != nil)
			return e;
		body = readall(w+"/body");
		if(index(body, "first line\nEND") < 0)
			return sys->sprint("the edit did not reach the window: %q", body);
	}
	put(w+"/ctl", "clean\n");
	if((e := deltag(w)) != nil)
		return e;
	sys->sleep(500);
	if(!alive())
		return "Xenith stopped answering after Del";
	if(pipewrite(wfd, "after\n") >= 0)
		return "the window's reader still holds the pipe after Del";
	return nil;
}

pipeopen(): (ref Sys->FD, string)
{
	wfd := sys->open(PIPE+"/data", Sys->OWRITE);
	if(wfd == nil)
		return (nil, sys->sprint("open %s/data: %r (not bound by the test?)", PIPE));
	return (wfd, nil);
}

streamget(): string
{
	(wfd, e) := pipeopen();
	if(e != nil)
		return e;
	w := newwin(PIPE+"/data1");
	if(w == nil)
		return sys->sprint("no window: %r");
	if((e = put(w+"/ctl", "get\n")) != nil)
		return e;
	return streamwin(w, wfd, 1);
}

# the user's way: B3 on the name in another window
streamlook(): string
{
	(wfd, e) := pipeopen();
	if(e != nil)
		return e;
	w := newwin("/tmp/xrace-look");
	if(w == nil)
		return sys->sprint("no window: %r");
	name := PIPE+"/data1";
	put(w+"/body", name+"\n");
	efd := sys->open(w+"/event", Sys->ORDWR);
	if(efd == nil)
		return sys->sprint("event: %r");
	sys->fprint(efd, "ML%d %d\n", 0, len name);	# L: a look in the body
	efd = nil;
	sys->sleep(500);
	put(w+"/ctl", "clean\n");
	put(w+"/ctl", "delete\n");
	if(!alive())
		return "Xenith stopped answering after the look";
	id := winid(name);
	if(id == nil)
		return "the look opened no window on "+name;
	return streamwin(X+"/"+id, wfd, 0);
}

# a pipe holding a line has a size, the line's: read past it, it waits
streamfull(): string
{
	(wfd, e) := pipeopen();
	if(e != nil)
		return e;
	sys->fprint(wfd, "already\n");
	w := newwin(PIPE+"/data1");
	if(w == nil)
		return sys->sprint("no window: %r");
	if((e = put(w+"/ctl", "get\n")) != nil)
		return e;
	sys->sleep(500);
	if(!alive())
		return "Xenith stopped answering with the file open";
	if(index(readall(w+"/body"), "already") < 0)
		return "the line held is not in the window";
	put(w+"/ctl", "clean\n");
	if((e = deltag(w)) != nil)
		return e;
	sys->sleep(500);
	if(!alive())
		return "Xenith stopped answering after Del";
	return nil;
}

# the id of the window whose tag starts with name, or nil
winid(name: string): string
{
	for(l := lines(readall(X+"/index")); l != nil; l = tl l){
		(n, f) := sys->tokenize(hd l, " \t");
		if(n >= 6){
			id := hd f;
			for(i := 0; i < 5; i++)
				f = tl f;
			if(hd f == name)
				return id;
		}
	}
	return nil;
}

lines(s: string): list of string
{
	(nil, l) := sys->tokenize(s, "\n");
	return l;
}

# Del run from the window's tag, as its user would: a window the user
# opened (by a look) is not a client's to delete through ctl
deltag(w: string): string
{
	tag := readall(w+"/tag");
	q := index(tag, "Del");
	if(q < 0)
		return "no Del in the tag: "+tag;
	efd := sys->open(w+"/event", Sys->ORDWR);
	if(efd == nil)
		return sys->sprint("event: %r");
	sys->fprint(efd, "Mx%d %d\n", q, q+3);	# x: the tag
	return nil;
}

# a write to a pipe its reader has left raises "write on closed pipe"
pipewrite(fd: ref Sys->FD, s: string): int
{
	{
		return sys->fprint(fd, "%s", s);
	}exception{
	"*" =>
		return -1;
	}
}

# xenith_hostile's files (xenith_race_test.sh starts it before Xenith)
H: con "/tmp/xrace-hostile";
FIFO: con "/tmp/xrace-fifo";

# Xenith answers within ms, and its +Errors window says what it told
answers(ms: int, what: string): string
{
	sys->sleep(ms);
	if(!alive())
		return "Xenith stopped answering after "+what;
	return nil;
}

# a window's text Put to a file that never answers a write (Put with
# its name, from the tag: Put to the window's own name, never read, is
# refused before it writes): the save waits in the background, and Del
# (killing it) comes back
streamput(): string
{
	w := newwin("/tmp/xrace-put");
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/body", "text\n");
	cmd := "Put "+H+"/never";
	put(w+"/tag", " "+cmd);
	efd := sys->open(w+"/event", Sys->ORDWR);
	if(efd == nil)
		return sys->sprint("event: %r");
	q := index(readall(w+"/tag"), cmd);
	sys->fprint(efd, "Mx%d %d\n", q, q+len cmd);
	efd = nil;
	if((e := answers(500, cmd)) != nil)
		return e;
	put(w+"/ctl", "clean\n");
	if((e = put(w+"/ctl", "delete\n")) != nil)
		return e;
	return answers(500, "Del of the window saving");
}

# Edit's r reads for a second at most, e the same, and w writes in the
# background: each command comes back
streamedit(): string
{
	w := newwin("/tmp/xrace-edit");
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/body", "start\n");
	t0 := sys->millisec();
	put(w+"/edit", "$r "+H+"/slow");
	put(w+"/edit", "$r "+H+"/never");
	put(w+"/edit", "$r "+H+"/endless");
	if((dt := sys->millisec() - t0) > 6000)
		return sys->sprint("three Edit r of streams took %d ms", dt);
	body := readall(w+"/body");
	if(index(body, "endless text") < 0)
		return "Edit r of an endless file put none of it in";
	if(len body > 2*1024*1024)
		return sys->sprint("Edit r of an endless file put %d characters in", len body);
	put(w+"/edit", "w "+H+"/never");
	put(w+"/edit", "e "+H+"/late");
	if((e := answers(500, "Edit w and e on streams")) != nil)
		return e;
	put(w+"/ctl", "clean\n");
	put(w+"/ctl", "delete\n");
	return nil;
}

# a FIFO with nothing at its other end: its open waits, so the load and
# the save do theirs in the background; Del kills them
fifoopen(): string
{
	w := newwin(FIFO);
	if(w == nil)
		return sys->sprint("no window: %r");
	if((e := put(w+"/ctl", "get\n")) != nil)
		return e;
	if((e = answers(500, "a get of "+FIFO)) != nil)
		return e;
	put(w+"/body", "x\n");
	if((e = put(w+"/ctl", "put\n")) != nil)
		return e;
	if((e = answers(500, "Put to "+FIFO)) != nil)
		return e;
	put(w+"/ctl", "clean\n");
	put(w+"/ctl", "delete\n");
	return answers(500, "Del");
}

# Typing waits in its window's cache until it is committed, and a load
# in the background puts its chunks straight into the file: a chunk that
# came while the typing waited went into the text with no undo record,
# and the typing was put in after it where the text had been, so the
# undo history no longer fitted the text. A file still loading after
# seconds is a stream (slow: a line every second or two)
streamtyping(): string
{
	pfd := sys->open("#m/pointer", Sys->OWRITE);
	kfd := sys->open("#c/keyboard", Sys->OWRITE);
	if(pfd == nil || kfd == nil)
		return sys->sprint("pointer or keyboard: %r");
	w := newwin(H+"/slow");
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/ctl", "get\n");
	put(w+"/ctl", "growfull\n");
	sys->sleep(2500);	# a line or two in
	ptr(pfd, 60, 500, 0);	# below the text: the caret at its end, where the next line goes
	sys->sleep(300);
	ptr(pfd, 60, 500, 1);
	ptr(pfd, 60, 500, 0);
	sys->sleep(300);
	sys->fprint(kfd, "xy");
	sys->sleep(4000);	# more lines while the typing waits
	before := readall(X+"/"+errorsid()+"/body");
	# Undo from the tag, as its user would, twice: before anything a
	# client does (which reads the rest of a loading file first)
	tag := readall(w+"/tag");
	q := index(tag, "Undo");
	if(q < 0){
		put(w+"/tag", " Undo");
		tag = readall(w+"/tag");
		q = index(tag, "Undo");
	}
	efd := sys->open(w+"/event", Sys->ORDWR);
	if(efd == nil)
		return sys->sprint("event: %r");
	sys->fprint(efd, "Mx%d %d\n", q, q+4);
	sys->sleep(300);
	sys->fprint(efd, "Mx%d %d\n", q, q+4);
	sys->sleep(300);
	efd = nil;
	body := readall(w+"/body");
	errs := readall(X+"/"+errorsid()+"/body");
	put(w+"/ctl", "clean\n");
	put(w+"/ctl", "delete\n");
	if(len errs > len before && index(errs[len before:], "no longer matched") >= 0)
		return "the undo history no longer fitted the text: "+errs[len before:];
	if(index(before, "no longer matched") >= 0)
		return "the undo history no longer fitted the text: "+before;
	if(index(body, "slow line") < 0)
		return "the file's text is gone: "+body;
	return nil;
}

# A PDF's window with no room for its body (another grown over the
# column), the document set again while it has none: its text's buffer
# off the screen was asked for with the body's empty rectangle at every
# redraw, and refused ("bad rectangle" on the emulator's output, which
# xenith_inside.sh fails a run on), and the text drew on the screen
docsqueezed(): string
{
	pdf := newwin("/tests/page/three.pdf");
	other := newwin("/tmp/xrace-squeeze");
	if(pdf == nil || other == nil)
		return sys->sprint("no window: %r");
	put(pdf+"/ctl", "get\n");
	sys->sleep(1000);
	put(other+"/body", "the other window\n");
	# squeezed each way a window is, and the document set again while
	# it is: Render, fit, a sheet, refresh
	sq := array[] of {"growmax", "growfull", "grow"};
	dc := array[] of {"refresh", "fit page", "render", "sheet 2", "scale 150"};
	for(i := 0; i < len sq; i++){
		put(other+"/ctl", sq[i]+"\n");
		sys->sleep(300);
		for(j := 0; j < len dc; j++){
			put(pdf+"/doc/ctl", dc[j]+"\n");
			sys->sleep(100);
		}
	}
	sys->sleep(500);
	put(other+"/ctl", "clean\n");
	put(other+"/ctl", "delete\n");
	put(pdf+"/ctl", "delete\n");
	return answers(200, "the squeeze");
}

# A name with a bar in it (quoted in the tag): settag took the name's bar
# for the one that ends the commands, and kept all after it as the
# user's text behind a new list of commands, every time; the tag grew
# by itself to 300K in a fuzz run
barname(): string
{
	w := newwin("/tmp/xrace|bar");
	if(w == nil)
		return sys->sprint("no window: %r");
	put(w+"/body", "text\n");
	before := readall(w+"/tag");
	if(index(before, "xrace|bar") < 0)
		return "the name is not in the tag: "+before;
	for(i := 0; i < 20; i++){
		put(w+"/ctl", "dirty\n");
		put(w+"/ctl", "clean\n");
	}
	after := readall(w+"/tag");
	put(w+"/ctl", "delete\n");
	n := 0;
	for(s := after; (j := index(s, "Del")) >= 0; s = s[j+3:])
		n++;
	if(n != 1 || len after > len before + 10)
		return sys->sprint("the tag was %q, and %d characters after 20 changes, %d Del in it", before, len after, n);
	return nil;
}
