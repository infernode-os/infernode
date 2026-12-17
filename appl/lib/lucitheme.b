implement Lucitheme;

#
# lucitheme.b — Lucifer theme loader
#
# Reads a colour palette from Plan 9–style flat files.
# /lib/lucifer/theme/current names the active theme;
# /lib/lucifer/theme/<name> defines key-value colour pairs.
# Writing a name to current switches every program that watches it:
# serve() puts current and event, served, before the theme directory,
# a write of current is kept in the file under it and a read of event
# waits for the next switch (watch reads it; nothing polls).
#
# File format: one "key RRGGBB" per line, # comments, blank lines ignored.
# Missing keys or unreadable files fall back to Brimstone defaults.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator, Navop: import styxservers;

include "lucitheme.m";

THEMEDIR: con "/lib/lucifer/theme/";

# Parse a single hex digit.  Returns 0–15 or -1.
hexdig(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

# Parse a 6-digit hex RGB string into an RGBA int (alpha FF).
# Returns (value, 1) on success, (0, 0) on error.
#
# The value is returned alongside an explicit ok flag rather than as a
# sentinel (e.g. -1) on its own: it is an RRGGBBAA pixel packed into a
# 32-bit Limbo int, and any colour whose red channel is >= 0x80 --
# which is most of a light theme's near-white colours, since the alpha
# byte this always appends is 0xFF -- sets the sign bit and comes back
# negative. A caller that read "value < 0" as "parse failed" (as this
# one used to) silently drops every such colour and keeps whatever the
# theme's built-in fallback had there instead. On Halo (bg FFFFEA,
# header EAFFFF, border CCCCBB, ...) that meant the desktop's own
# hand-drawn zones kept Brimstone's dark background and header while
# Halo's accent (2266CC, red channel 0x22) came through fine -- the
# highlight changed, the background didn't.
parsehex(s: string): (int, int)
{
	if(len s != 6)
		return (0, 0);
	v := 0;
	for(i := 0; i < 6; i++) {
		d := hexdig(s[i]);
		if(d < 0)
			return (0, 0);
		v = (v << 4) | d;
	}
	return ((v << 8) | 16rFF, 1);
}

# Read a whole file as a string, as many reads as it takes (a theme
# with comments passes 4K, and a key read from the first 4K alone was
# silently its fallback), to a limit no theme comes near.  nil on error.
Maxfile: con 64*1024;
readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[Maxfile] of byte;
	n := 0;
	while(n < len buf && (r := sys->read(fd, buf[n:], len buf - n)) > 0)
		n += r;
	if(n <= 0)
		return nil;
	return string buf[0:n];
}

# Strip leading/trailing whitespace and newlines.
strip(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	return s[i:j];
}

# Apply a key-value pair to a Theme.
setkey(th: ref Theme, key: string, val: int)
{
	case key {
	"bg" =>		th.bg = val;
	"border" =>	th.border = val;
	"windowborder" => th.windowborder = val;
	"header" =>	th.header = val;
	"accent" =>	th.accent = val;
	"text" =>	th.text = val;
	"text2" =>	th.text2 = val;
	"dim" =>	th.dim = val;
	"label" =>	th.label = val;
	"human" =>	th.human = val;
	"veltro" =>	th.veltro = val;
	"input" =>	th.input = val;
	"cursor" =>	th.cursor = val;
	"red" =>	th.red = val;
	"green" =>	th.green = val;
	"yellow" =>	th.yellow = val;
	"progbg" =>	th.progbg = val;
	"progfg" =>	th.progfg = val;
	"codebg" =>	th.codebg = val;
	"menubg" =>	th.menubg = val;
	"menuborder" =>	th.menuborder = val;
	"menuhilit" =>	th.menuhilit = val;
	"menutext" =>	th.menutext = val;
	"menudim" =>	th.menudim = val;
	"editbg" =>	th.editbg = val;
	"edittext" =>	th.edittext = val;
	"editcursor" =>	th.editcursor = val;
	"editlineno" =>	th.editlineno = val;
	"editstatus" =>	th.editstatus = val;
	"editstattext" => th.editstattext = val;
	"editscroll" =>	th.editscroll = val;
	"editthumb" =>	th.editthumb = val;
	"editunfocused" => th.editunfocused = val;
	"edithold" =>	th.edithold = val;
	"diagbg" =>	th.diagbg = val;
	"diagnode" =>	th.diagnode = val;
	"diagborder" =>	th.diagborder = val;
	"diagtext" =>	th.diagtext = val;
	"diagtext2" =>	th.diagtext2 = val;
	"diagacc" =>	th.diagacc = val;
	"diaggreen" =>	th.diaggreen = val;
	"diagred" =>	th.diagred = val;
	"diagyellow" =>	th.diagyellow = val;
	"diaggrid" =>	th.diaggrid = val;
	"pie0" =>	th.pie0 = val;
	"pie1" =>	th.pie1 = val;
	"pie2" =>	th.pie2 = val;
	"pie3" =>	th.pie3 = val;
	"pie4" =>	th.pie4 = val;
	"pie5" =>	th.pie5 = val;
	"pie6" =>	th.pie6 = val;
	"pie7" =>	th.pie7 = val;
	"menuhilittext" => th.menuhilittext = val;
	"hover" =>	th.hover = val;
	"hovertext" =>	th.hovertext = val;
	"press" =>	th.press = val;
	"presstext" =>	th.presstext = val;
	"selbg" =>	th.selbg = val;
	"seltext" =>	th.seltext = val;
	"windowborderdim" => th.windowborderdim = val;
	"desktop" =>	th.desktop = val;
	}
}

brimstone(): ref Theme
{
	return ref Theme(
		# Core UI
		int 16r080808FF,	# bg
		int 16r242424FF,	# border
		int 16r0A0A0AFF,	# header
		int 16rE8553AFF,	# accent
		int 16rCCCCCCFF,	# text
		int 16r999999FF,	# text2
		int 16r858585FF,	# dim
		int 16r858585FF,	# label

		# Conversation
		int 16r1E2028FF,	# human
		int 16r0E1418FF,	# veltro
		int 16r1C1C1CFF,	# input
		int 16rE8553AFF,	# cursor

		# Status / semantic
		int 16rCC5555FF,	# red
		int 16r44AA44FF,	# green
		int 16rAAAA44FF,	# yellow
		int 16r1A1A1AFF,	# progbg
		int 16r3388CCFF,	# progfg

		# Code blocks
		int 16r1A1A2AFF,	# codebg

		# Menu
		int 16r0D0D0DFF,	# menubg
		int 16r2A2A2AFF,	# menuborder
		int 16r1E1E1EFF,	# menuhilit
		int 16rCCCCCCFF,	# menutext
		int 16r666666FF,	# menudim

		# Editor
		int 16r0D0D0DFF,	# editbg
		int 16rCCCCCCFF,	# edittext
		int 16rE8553AFF,	# editcursor
		int 16r7A7A7AFF,	# editlineno
		int 16r0A0A0AFF,	# editstatus
		int 16r999999FF,	# editstattext
		int 16r1A1A1AFF,	# editscroll
		int 16r666666FF,	# editthumb

		# Mermaid diagrams
		int 16r1E1E2EFF,	# diagbg
		int 16r313244FF,	# diagnode
		int 16r89B4FAFF,	# diagborder
		int 16rCDD6F4FF,	# diagtext
		int 16r9AA2AEFF,	# diagtext2
		int 16r89B4FAFF,	# diagacc
		int 16rA6E3A1FF,	# diaggreen
		int 16rF38BA8FF,	# diagred
		int 16rF9E2AFFF,	# diagyellow
		int 16r45475AFF,	# diaggrid
		int 16r89B4FAFF,	# pie0
		int 16rA6E3A1FF,	# pie1
		int 16rF9E2AFFF,	# pie2
		int 16rF38BA8FF,	# pie3
		int 16rCBA6F7FF,	# pie4
		int 16r94E2D5FF,	# pie5
		int 16rFAB387FF,	# pie6
		int 16r89DCEBFF,	# pie7

		# Window chrome (trailing field — see lucitheme.m)
		int 16r1A1A1AFF,	# windowborder — subdued frame around wmclient apps

		# A shell window's text (trailing fields — see lucitheme.m)
		int 16r8A8A8AFF,	# editunfocused
		int 16r6FA3E0FF,	# edithold

		# Interaction (trailing fields — see lucitheme.m)
		int 16rCCCCCCFF,	# menuhilittext
		int 16r1E1E1EFF,	# hover
		int 16rCCCCCCFF,	# hovertext
		int 16r2E2E2EFF,	# press
		int 16rEEEEEEFF,	# presstext
		int 16rE8553AFF,	# selbg
		int 16r080808FF,	# seltext
		int 16r1A1A1AFF,	# windowborderdim
		int 16r777777FF		# desktop: rio's
	);
}

gettheme(): ref Theme
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return brimstone();
	th := loadtheme(current());
	if(th == nil)
		return brimstone();
	return th;
}

loadtheme(name: string): ref Theme
{
	sys = load Sys Sys->PATH;
	if(!validname(name))
		return nil;
	data := readfile(THEMEDIR + name);
	if(data == nil)
		return nil;
	th := brimstone();
	# not Brimstone's when the theme does not set them: a light
	# theme's shell text would be a dark theme's grey, and its
	# selection Brimstone's orange
	th.editunfocused = th.edithold = 0;	# no colour parse() gives
	th.menuhilittext = th.hover = th.hovertext = th.press = th.presstext = 0;
	th.selbg = th.seltext = th.windowborderdim = th.desktop = 0;
	for(l := parse(data); l != nil; l = tl l){
		(key, val) := hd l;
		setkey(th, key, val);
	}
	derive(th);
	return th;
}

# The roles a theme did not set, from the ones they used to borrow:
# a theme written before them looks as it did, except that the text on
# each ground now reads.  libtk/colrs.c makes the same.
derive(th: ref Theme)
{
	if(th.editunfocused == 0)
		th.editunfocused = th.text2;
	if(th.edithold == 0)
		th.edithold = th.accent;
	if(th.menuhilittext == 0)
		th.menuhilittext = readable(th.menutext, th.menuhilit);
	if(th.hover == 0)
		th.hover = th.menuhilit;
	if(th.hovertext == 0)
		th.hovertext = readable(th.text, th.hover);
	if(th.press == 0)
		th.press = th.hover;
	if(th.presstext == 0)
		th.presstext = readable(th.hovertext, th.press);
	if(th.selbg == 0)
		th.selbg = th.accent;
	if(th.seltext == 0)
		th.seltext = readable(th.bg, th.selbg);
	if(th.windowborderdim == 0)
		th.windowborderdim = th.windowborder;
	if(th.desktop == 0)
		th.desktop = int 16r777777FF;	# rio's background
}

# sRGB to linear light, times 10^6, by the 8-bit value
lin := array[256] of {
	0, 304, 607, 911, 1214, 1518, 1821, 2125,
	2428, 2732, 3035, 3347, 3677, 4025, 4391, 4777,
	5182, 5605, 6049, 6512, 6995, 7499, 8023, 8568,
	9134, 9721, 10330, 10960, 11612, 12286, 12983, 13702,
	14444, 15209, 15996, 16807, 17642, 18500, 19382, 20289,
	21219, 22174, 23153, 24158, 25187, 26241, 27321, 28426,
	29557, 30713, 31896, 33105, 34340, 35601, 36889, 38204,
	39546, 40915, 42311, 43735, 45186, 46665, 48172, 49707,
	51269, 52861, 54480, 56128, 57805, 59511, 61246, 63010,
	64803, 66626, 68478, 70360, 72272, 74214, 76185, 78187,
	80220, 82283, 84376, 86500, 88656, 90842, 93059, 95307,
	97587, 99899, 102242, 104616, 107023, 109462, 111932, 114435,
	116971, 119538, 122139, 124772, 127438, 130136, 132868, 135633,
	138432, 141263, 144128, 147027, 149960, 152926, 155926, 158961,
	162029, 165132, 168269, 171441, 174647, 177888, 181164, 184475,
	187821, 191202, 194618, 198069, 201556, 205079, 208637, 212231,
	215861, 219526, 223228, 226966, 230740, 234551, 238398, 242281,
	246201, 250158, 254152, 258183, 262251, 266356, 270498, 274677,
	278894, 283149, 287441, 291771, 296138, 300544, 304987, 309469,
	313989, 318547, 323143, 327778, 332452, 337164, 341914, 346704,
	351533, 356400, 361307, 366253, 371238, 376262, 381326, 386429,
	391572, 396755, 401978, 407240, 412543, 417885, 423268, 428690,
	434154, 439657, 445201, 450786, 456411, 462077, 467784, 473531,
	479320, 485150, 491021, 496933, 502886, 508881, 514918, 520996,
	527115, 533276, 539479, 545724, 552011, 558340, 564712, 571125,
	577580, 584078, 590619, 597202, 603827, 610496, 617207, 623960,
	630757, 637597, 644480, 651406, 658375, 665387, 672443, 679542,
	686685, 693872, 701102, 708376, 715694, 723055, 730461, 737910,
	745404, 752942, 760525, 768151, 775822, 783538, 791298, 799103,
	806952, 814847, 822786, 830770, 838799, 846873, 854993, 863157,
	871367, 879622, 887923, 896269, 904661, 913099, 921582, 930111,
	938686, 947307, 955973, 964686, 973445, 982251, 991102, 1000000
};

# relative luminance (WCAG 2), times 10^6
luminance(c: int): int
{
	r := big lin[(c >> 24) & 16rFF];
	g := big lin[(c >> 16) & 16rFF];
	b := big lin[(c >> 8) & 16rFF];
	return int ((big 2126*r + big 7152*g + big 722*b) / big 10000);	# the sum passes an int
}

contrast(a, b: int): int
{
	la := luminance(a) + 50000;
	lb := luminance(b) + 50000;
	if(la < lb)
		(la, lb) = (lb, la);
	return 100*la / lb;
}

readable(fg, bg: int): int
{
	if(contrast(fg, bg) >= 450)
		return fg;
	black := int 16r000000FF;
	white := int 16rFFFFFFFF;
	if(contrast(black, bg) >= contrast(white, bg))
		return black;
	return white;
}

entries(name: string): list of (string, int)
{
	sys = load Sys Sys->PATH;
	if(!validname(name))
		return nil;
	return parse(readfile(THEMEDIR + name));
}

# "key RRGGBB" lines, in order; comments, blanks and bad colours skipped
parse(data: string): list of (string, int)
{
	r: list of (string, int);
	(nil, lines) := sys->tokenize(data, "\n");
	for(; lines != nil; lines = tl lines) {
		line := strip(hd lines);
		if(len line == 0 || line[0] == '#')
			continue;
		(ntoks, toks) := sys->tokenize(line, " \t");
		if(ntoks < 2)
			continue;
		(val, ok) := parsehex(hd tl toks);
		if(ok)
			r = (hd toks, val) :: r;
	}
	l: list of (string, int);
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

current(): string
{
	sys = load Sys Sys->PATH;
	name := strip(readfile(THEMEDIR + "current"));
	if(name == nil)
		return "brimstone";
	return name;
}

# a theme's name is a file in THEMEDIR, not a path and not one of the
# served files: a read of event waits for the next switch
validname(name: string): int
{
	if(name == nil || name == "current" || name == "event" || name[0] == '.')
		return 0;
	for(i := 0; i < len name; i++)
		if(name[i] == '/' || name[i] == ' ' || name[i] == '\t' || name[i] == '\n')
			return 0;
	return 1;
}

settheme(name: string): string
{
	sys = load Sys Sys->PATH;
	if(!validname(name))
		return "invalid theme name";
	if(sys->stat(THEMEDIR + name).t0 < 0)
		return "no theme " + name;
	fd := sys->open(THEMEDIR + "current", Sys->OWRITE|Sys->OTRUNC);
	if(fd == nil)
		fd = sys->create(THEMEDIR + "current", Sys->OWRITE, 8r644);
	if(fd == nil)
		return sys->sprint("cannot write %scurrent: %r", THEMEDIR);
	b := array of byte name;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("cannot write %scurrent: %r", THEMEDIR);
	return nil;
}

watch(): chan of string
{
	sys = load Sys Sys->PATH;
	c := chan[1] of string;
	fd := sys->open(THEMEDIR + "event", Sys->OREAD);
	if(fd != nil)
		spawn watcher(c, fd);
	return c;
}

watcher(c: chan of string, fd: ref Sys->FD)
{
	buf := array[Sys->NAMEMAX] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0) {
		# never block on a slow reader: one pending change is enough,
		# since the reader loads whatever is current when it gets to it
		alt {
		c <-= strip(string buf[0:n]) =>
			;
		* =>
			;
		}
	}
}

#
# The server: current (read the name, write a name to switch) and event
# (a read waits for the next switch and gives the name), mounted before
# the theme directory, so the themes' files are still the directory's
# and a write of current, whoever makes it, reaches every watcher.  The
# name written is kept in the directory's own current, opened before
# the mount.  Each open of event has its own pending name.
#
Qroot, Qcurrent, Qevent: con big iota;

Evq: adt {
	fid:	int;
	name:	string;		# a switch not yet read, or nil
	rd:	ref Tmsg.Read;	# a read waiting
};

serve(): string
{
	sys = load Sys Sys->PATH;
	if(sys->stat(THEMEDIR + "event").t0 >= 0)
		return nil;	# served already
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	if(styx == nil || styxservers == nil)
		return sys->sprint("cannot load styx: %r");
	styx->init();
	styxservers->init(styx);
	keep := sys->open(THEMEDIR + "current", Sys->ORDWR);
	if(keep == nil)
		keep = sys->create(THEMEDIR + "current", Sys->ORDWR, 8r644);
	if(keep == nil)
		return sys->sprint("cannot open %scurrent: %r", THEMEDIR);
	name := current();
	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		return sys->sprint("pipe: %r");
	navops := chan of ref Navop;
	spawn navigator(navops);
	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), Qroot);
	fds[0] = nil;
	pidc := chan of int;
	spawn themesrv(tchan, srv, navops, keep, name, pidc);
	<-pidc;
	if(sys->mount(fds[1], nil, "/lib/lucifer/theme", Sys->MBEFORE, nil) < 0)
		return sys->sprint("mount %s: %r", THEMEDIR);
	return nil;
}

themesrv(tchan: chan of ref Tmsg, srv: ref Styxserver, navops: chan of ref Navop,
	keep: ref Sys->FD, name: string, pidc: chan of int)
{
	# a name space of its own, made before the mount: the server looks
	# for a theme's file in the directory, never through itself
	pidc <-= sys->pctl(Sys->NEWFD|Sys->FORKNS, srv.fd.fd :: keep.fd :: nil);
	evqs: list of ref Evq;
Serve:
	while((gm := <-tchan) != nil) {
		pick m := gm {
		Readerror =>
			break Serve;
		Open =>
			f := srv.open(m);
			if(f != nil && f.path == Qevent)
				evqs = ref Evq(m.fid, nil, nil) :: evqs;
		Read =>
			(f, err) := srv.canread(m);
			if(f == nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			case f.path {
			Qcurrent =>
				srv.reply(styxservers->readstr(m, name + "\n"));
			Qevent =>
				for(l := evqs; l != nil; l = tl l)
					if((hd l).fid == m.fid) {
						(hd l).rd = m;
						evreply(srv, hd l);
					}
			* =>
				srv.read(m);
			}
		Write =>
			(f, err) := srv.canwrite(m);
			if(f == nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			if(f.path != Qcurrent) {
				srv.reply(ref Rmsg.Error(m.tag, "permission denied"));
				break;
			}
			new := strip(string m.data);
			if(!validname(new)) {
				srv.reply(ref Rmsg.Error(m.tag, "invalid theme name"));
				break;
			}
			if(sys->stat(THEMEDIR + new).t0 < 0) {
				srv.reply(ref Rmsg.Error(m.tag, "no theme " + new));
				break;
			}
			# kept in the directory's file, for the next session
			d := sys->nulldir;
			d.length = big 0;
			sys->fwstat(keep, d);
			b := array of byte new;
			sys->pwrite(keep, b, len b, big 0);
			srv.reply(ref Rmsg.Write(m.tag, len m.data));
			if(new != name) {
				name = new;
				for(l := evqs; l != nil; l = tl l) {
					(hd l).name = name;
					evreply(srv, hd l);
				}
			}
		Flush =>
			for(l := evqs; l != nil; l = tl l)
				if((hd l).rd != nil && (hd l).rd.tag == m.oldtag)
					(hd l).rd = nil;
			srv.default(gm);
		Clunk =>
			nl: list of ref Evq;
			for(l := evqs; l != nil; l = tl l)
				if((hd l).fid != m.fid)
					nl = hd l :: nl;
			evqs = nl;
			srv.clunk(m);
		* =>
			srv.default(gm);
		}
	}
	navops <-= nil;
}

# a waiting read given the switch it waits for, if there is one
evreply(srv: ref Styxserver, e: ref Evq)
{
	if(e.rd == nil || e.name == nil)
		return;
	# a stream, not a file: each read is the next switch, whatever its offset
	b := array of byte (e.name + "\n");
	if(len b > e.rd.count)
		b = b[0:e.rd.count];
	srv.reply(ref Rmsg.Read(e.rd.tag, b));
	e.rd = nil;
	e.name = nil;
}

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);
		Walk =>
			if(n.path != Qroot) {
				n.reply <-= (nil, "not a directory");
				continue;
			}
			case n.name {
			".." =>
				n.reply <-= dirgen(Qroot);
			"current" =>
				n.reply <-= dirgen(Qcurrent);
			"event" =>
				n.reply <-= dirgen(Qevent);
			* =>
				n.reply <-= (nil, "file does not exist");
			}
		Readdir =>
			if(n.path == Qroot)
				for(i := n.offset; i < 2 && i < n.offset + n.count; i++)
					n.reply <-= dirgen(Qcurrent + big i);
			n.reply <-= (nil, nil);
		}
	}
}

dirgen(p: big): (ref Sys->Dir, string)
{
	d := ref sys->zerodir;
	d.qid.path = p;
	d.uid = d.gid = "theme";
	case p {
	Qroot =>
		d.name = ".";
		d.qid.qtype = Sys->QTDIR;
		d.mode = Sys->DMDIR | 8r555;
	Qcurrent =>
		d.name = "current";
		d.mode = 8r666;
	Qevent =>
		d.name = "event";
		d.mode = 8r444;
	* =>
		return (nil, "file does not exist");
	}
	return (d, nil);
}

# the user's theme directory is bound over the system's: a name can
# appear in both
member(s: string, a: array of string): int
{
	for(i := 0; i < len a; i++)
		if(a[i] == s)
			return 1;
	return 0;
}

themes(): list of string
{
	sys = load Sys Sys->PATH;
	fd := sys->open(THEMEDIR, Sys->OREAD);
	if(fd == nil)
		return nil;
	names: array of string;
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			if(validname(d[i].name) && (d[i].mode & Sys->DMDIR) == 0 && !member(d[i].name, names)){
				a := array[len names + 1] of string;
				a[0:] = names;
				a[len names] = d[i].name;
				names = a;
			}
	}
	# insertion sort: a handful of names
	for(i := 1; i < len names; i++)
		for(j := i; j > 0 && names[j] < names[j-1]; j--)
			(names[j], names[j-1]) = (names[j-1], names[j]);
	l: list of string;
	for(i = len names - 1; i >= 0; i--)
		l = names[i] :: l;
	return l;
}
