implement Vidcodec;

#
# vidcodec - a video feed's frames as H.264 between machines, through
# codec(3), the host's media hardware.
#
#	mount -a {vidcodec -e /mnt/video/0} /mnt/video/0	# beside the feed
#	mount {vidcodec /n/far/video/0} /mnt/video		# on the viewer
#
# -e reads the feed's fmt and frame (vid9p(4), camsrv(4): I420, frame N
# the framesize bytes at N*framesize) and serves, beside them,
#
#	h264/ctl	"bitrate N" and "keyint N", taking effect when the
#			encoder next starts; read back
#	h264/fmt	"h264 <w> <h> <fps>"
#	h264/index	frame N's record at offset N*32: "<off> <len> <key>"
#			padded to 31 bytes and a newline: its picture's place
#			in data, and 1 if it is a key picture (parameter sets
#			first), which a decoder may begin at
#	h264/data	the pictures end to end, Annex B, offsets only growing
#
# H.264 pictures follow from those before them, so they are made in
# order: the first read of a record starts an encoder at that frame
# (a key picture), which follows the feed while records are read and
# stops when none has been read for a while.  A record for a frame not
# yet encoded waits for it; one older than the last NKEEP pictures, or
# before the encoder began, is "frame expired".  An encoder that falls
# behind the feed (frame expired) starts again at the feed's newest
# frame, with a key picture.
#
# Without -e, reads such a feed's h264/ and serves 0/{ctl,fmt,frame,
# status,layer/} as vid9p does, so wm/camera, vidplay9p and vision(4)
# read it as they read any feed.  A read of frame N starts a decoder at
# the newest key picture at or before N, which decodes on in order,
# fetching DEPTH pictures ahead, while frames are read; the last NKEEP
# frames are kept.  status and ctl are the feed's, read and written
# through.
#
# Both ends find the hardware at /dev/codec (codec(3); bound there, it
# may be another machine's), or #Ψ/codec.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import Styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator: import styxservers;
	nametree: Nametree;
	Tree: import nametree;
include "parread.m";
	parread: Parread;

Vidcodec: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

Qroot, Qdir, Qctl, Qfmt, Qindex, Qdata, Qframe, Qstatus, Qlayer: con iota;
RECLEN: con 32;
NKEEP: con 120;		# pictures (encoder) or frames (decoder) kept
DEPTH: con 4;		# pictures fetched ahead by the decoder
IDLE: con 5000;		# ms with no read come or waiting before the encoder or decoder stops
WAYS: con 4;		# reads in flight for one picture's bytes

Pic: adt {
	n:	int;
	off:	big;
	b:	array of byte;
	key:	int;
};

Frm: adt {
	n:	int;
	b:	array of byte;
};

stderr: ref Sys->FD;
src: string;
codecdir: string;
w, h, fps, framesize: int;
bitrate := 2000000;
keyint := 0;
srv: ref Styxserver;
waiting: list of ref Tmsg.Read;
lastread := 0;		# millisec of the last read that wants the encoder or decoder

# the encoder's
pics: list of ref Pic;	# newest first
npics := 0;
nextoff := big 0;
encfirst := -1;		# the first frame of the running encoder, -1: none
encnext := -1;		# the frame it will make next
epics: chan of (ref Pic, string);

# the decoder's
frms: list of ref Frm;
nfrms := 0;
decnext := -1;		# the frame it will decode next, -1: none running
wanted := -1;		# the newest frame asked for
dfrms: chan of (int, ref Frm, string);	# a decoder's generation, a frame or why it ended
decgen := 0;		# bumped when a decoder is started; an older one's frames are dropped
index, data: ref Sys->FD;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	nametree = load Nametree Nametree->PATH;
	parread = load Parread Parread->PATH;
	arg := load Arg Arg->PATH;
	if(styx == nil || styxservers == nil || nametree == nil || parread == nil || arg == nil)
		fatal(sys->sprint("can't load a module: %r"));
	styx->init();
	styxservers->init(styx);
	nametree->init();
	arg->init(args);
	arg->setusage("vidcodec [-e] [-b bitrate] [-k keyint] feeddir");
	enc := 0;
	while((o := arg->opt()) != 0)
		case o {
		'e' =>	enc = 1;
		'b' =>	bitrate = int arg->earg();
		'k' =>	keyint = int arg->earg();
		* =>	arg->usage();
		}
	args = arg->argv();
	if(len args != 1)
		arg->usage();
	src = hd args;
	codecdir = "/dev/codec";
	(ok, nil) := sys->stat(codecdir + "/clone");
	if(ok < 0)
		codecdir = "#Ψ/codec";
	e: string;
	if(enc)
		(w, h, fps, e) = readfmt(src + "/fmt", "i420");
	else
		(w, h, fps, e) = readfmt(src + "/h264/fmt", "h264");
	if(e != nil)
		fatal(e);
	framesize = w*h + 2 * (w/2) * (h/2);
	if(keyint <= 0)
		keyint = fps;
	sys->pctl(Sys->NEWPGRP, nil);
	epics = chan of (ref Pic, string);
	dfrms = chan of (int, ref Frm, string);

	(tree, treeop) := nametree->start();
	tree.create(big Qroot, dir(".", Sys->DMDIR|8r555, Qroot));
	if(enc){
		tree.create(big Qroot, dir("h264", Sys->DMDIR|8r555, Qdir));
		tree.create(big Qdir, dir("ctl", 8r666, Qctl));
		tree.create(big Qdir, dir("fmt", 8r444, Qfmt));
		tree.create(big Qdir, dir("index", 8r444, Qindex));
		tree.create(big Qdir, dir("data", 8r444, Qdata));
	}else{
		index = sys->open(src + "/h264/index", Sys->OREAD);
		data = sys->open(src + "/h264/data", Sys->OREAD);
		if(index == nil || data == nil)
			fatal(sys->sprint("can't open %s/h264: %r", src));
		tree.create(big Qroot, dir("0", Sys->DMDIR|8r555, Qdir));
		tree.create(big Qdir, dir("ctl", 8r666, Qctl));
		tree.create(big Qdir, dir("fmt", 8r444, Qfmt));
		tree.create(big Qdir, dir("frame", 8r444, Qframe));
		tree.create(big Qdir, dir("status", 8r444, Qstatus));
		tree.create(big Qdir, dir("layer", Sys->DMDIR|8r555, Qlayer));
	}
	tc: chan of ref Tmsg;
	(tc, srv) = Styxserver.new(sys->fildes(0), Navigator.new(treeop), big Qroot);
	serve(tc, tree, enc);
}

fatal(s: string)
{
	sys->fprint(stderr, "vidcodec: %s\n", s);
	raise "fail:" + s;
}

dir(name: string, perm, qid: int): Sys->Dir
{
	d := sys->zerodir;
	d.name = name;
	d.uid = d.gid = "vidcodec";
	d.qid.path = big qid;
	if(perm & Sys->DMDIR)
		d.qid.qtype = Sys->QTDIR;
	d.mode = perm;
	return d;
}

# "<w> <h> i420 <fps>" or "h264 <w> <h> <fps>"
readfmt(f, kind: string): (int, int, int, string)
{
	s := readfile(f);
	if(s == nil)
		return (0, 0, 0, sys->sprint("can't read %s: %r", f));
	(nf, fl) := sys->tokenize(s, " \t\n");
	if(kind == "i420"){
		if(nf < 4 || hd tl tl fl != "i420")
			return (0, 0, 0, f + ": not an I420 feed: " + s);
		return (int hd fl, int hd tl fl, int hd tl tl tl fl, nil);
	}
	if(nf < 4 || hd fl != "h264")
		return (0, 0, 0, f + ": not an H.264 feed: " + s);
	return (int hd tl fl, int hd tl tl fl, int hd tl tl tl fl, nil);
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	s := "";
	b := array[8192] of byte;
	while((n := sys->read(fd, b, len b)) > 0)
		s += string b[0:n];
	return s;
}

# a field of a status line, "name=value"
field(s, name: string): string
{
	(nil, fl) := sys->tokenize(s, " \t\n");
	for(; fl != nil; fl = tl fl){
		f := hd fl;
		if(len f > len name && f[0:len name+1] == name + "=")
			return f[len name+1:];
	}
	return nil;
}

serve(tc: chan of ref Tmsg, tree: ref Tree, enc: int)
{
	for(;;) alt {
	tmsg := <-tc =>
		if(tmsg == nil){
			shutdown(tree);
			return;
		}
		pick tm := tmsg {
		Readerror =>
			shutdown(tree);
			return;
		Read =>
			c := srv.getfid(tm.fid);
			if(c == nil || !c.isopen){
				srv.reply(ref Rmsg.Error(tm.tag, Styxservers->Ebadfid));
				break;
			}
			case int c.path {
			Qroot or Qdir or Qlayer =>
				srv.read(tm);
			Qfmt =>
				if(enc)
					srv.reply(styxservers->readstr(tm, sys->sprint("h264 %d %d %d\n", w, h, fps)));
				else
					srv.reply(styxservers->readstr(tm, sys->sprint("%d %d i420 %d\n", w, h, fps)));
			Qctl =>
				if(enc)
					srv.reply(styxservers->readstr(tm, sys->sprint("bitrate %d\nkeyint %d\n", bitrate, keyint)));
				else
					passread(tm, c, "/ctl");
			Qstatus =>
				passread(tm, c, "/status");
			Qindex =>
				readindex(tm);
			Qdata =>
				readdata(tm);
			Qframe =>
				readframe(tm);
			* =>
				srv.reply(ref Rmsg.Error(tm.tag, "vidcodec: bad path"));
			}
		Write =>
			c := srv.getfid(tm.fid);
			if(c == nil || !c.isopen)
				srv.reply(ref Rmsg.Error(tm.tag, Styxservers->Ebadfid));
			else if(int c.path != Qctl)
				srv.reply(ref Rmsg.Error(tm.tag, Styxservers->Eperm));
			else if(!enc)
				spawn ctlwrite(tm);
			else if((e := ctl(string tm.data)) != nil)
				srv.reply(ref Rmsg.Error(tm.tag, e));
			else
				srv.reply(ref Rmsg.Write(tm.tag, len tm.data));
		Flush =>
			still: list of ref Tmsg.Read;
			for(l := waiting; l != nil; l = tl l)
				if((hd l).tag != tm.oldtag)
					still = hd l :: still;
			waiting = still;
			srv.default(tmsg);
		* =>
			srv.default(tmsg);
		}
	(p, e) := <-epics =>
		if(p != nil){
			addpic(p);
			encnext = p.n + 1;
		}else{
			encfirst = encnext = -1;	# the encoder has stopped
			if(e != nil && e != "idle")
				sys->fprint(stderr, "vidcodec: encoder: %s\n", e);
		}
		answerindex(e);
	(g, f, e) := <-dfrms =>
		# an earlier decoder's frames and end are not this one's: its
		# end, arriving after a new decoder started, stopped that one's
		# readers ("the decoder stopped" for a frame merely expired)
		if(g != decgen)
			continue;
		if(f != nil){
			addfrm(f);
			decnext = f.n + 1;
		}else if(e != "stale"){
			decnext = -1;
			if(e != nil && e != "idle")
				sys->fprint(stderr, "vidcodec: decoder: %s\n", e);
		}
		answerframes(e);
	}
}

shutdown(tree: ref Tree)
{
	tree.quit();
	fd := sys->open("/prog/" + string sys->pctl(0, nil) + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

passread(tm: ref Tmsg.Read, c: ref Styxservers->Fid, f: string)
{
	# read whole at offset 0 and kept with the fid: one open, one text
	if(tm.offset == big 0 || c.data == nil){
		s := readfile(src + f);
		if(s == nil){
			srv.reply(ref Rmsg.Error(tm.tag, sys->sprint("%r")));
			return;
		}
		c.data = array of byte s;
	}
	srv.reply(styxservers->readbytes(tm, c.data));
}

ctlwrite(tm: ref Tmsg.Write)
{
	fd := sys->open(src + "/ctl", Sys->OWRITE);
	if(fd == nil || sys->write(fd, tm.data, len tm.data) != len tm.data)
		srv.reply(ref Rmsg.Error(tm.tag, sys->sprint("%r")));
	else
		srv.reply(ref Rmsg.Write(tm.tag, len tm.data));
}

ctl(s: string): string
{
	(nf, fl) := sys->tokenize(s, " \t\n");
	if(nf == 2 && hd fl == "bitrate"){
		r := int hd tl fl;
		if(r < 10000 || r > 200000000)
			return "vidcodec: bitrate: 10000 to 200000000";
		bitrate = r;
		return nil;
	}
	if(nf == 2 && hd fl == "keyint"){
		k := int hd tl fl;
		if(k < 1 || k > 10000)
			return "vidcodec: keyint: 1 to 10000";
		keyint = k;
		return nil;
	}
	return "vidcodec: unknown control: " + s;
}

#
# The encoder's end
#

findpic(n: int): ref Pic
{
	for(l := pics; l != nil; l = tl l)
		if((hd l).n == n)
			return hd l;
	return nil;
}

addpic(p: ref Pic)
{
	p.off = nextoff;
	nextoff += big len p.b;
	pics = p :: pics;
	if(++npics > NKEEP){
		k: list of ref Pic;
		i := 0;
		for(l := pics; l != nil && i < NKEEP; l = tl l){
			k = hd l :: k;
			i++;
		}
		pics = nil;
		for(; k != nil; k = tl k)
			pics = hd k :: pics;
		npics = NKEEP;
	}
}

oldestpic(): int
{
	o := -1;
	for(l := pics; l != nil; l = tl l)
		o = (hd l).n;
	return o;
}

readindex(tm: ref Tmsg.Read)
{
	if(tm.offset % big RECLEN != big 0){
		srv.reply(ref Rmsg.Error(tm.tag, "vidcodec: read a record at a multiple of 32"));
		return;
	}
	n := int (tm.offset / big RECLEN);
	lastread = sys->millisec();
	if((p := findpic(n)) != nil){
		replyrec(tm, p);
		return;
	}
	if(encfirst < 0){
		# nothing running: an encoder begins at n, with a key picture
		pics = nil;
		npics = 0;
		encfirst = encnext = n;
		spawn encoder(n, bitrate, keyint);
	}else if(n < encnext){
		srv.reply(ref Rmsg.Error(tm.tag, "frame expired"));
		return;
	}
	waiting = tm :: waiting;
}

replyrec(tm: ref Tmsg.Read, p: ref Pic)
{
	rec := sys->sprint("%bd %d %d", p.off, len p.b, p.key);
	b := array[RECLEN] of {* => byte ' '};
	b[0:] = array of byte rec;
	b[RECLEN-1] = byte '\n';
	n := tm.count;
	if(n > RECLEN)
		n = RECLEN;
	srv.reply(ref Rmsg.Read(tm.tag, b[0:n]));
}

answerindex(e: string)
{
	still: list of ref Tmsg.Read;
	for(l := waiting; l != nil; l = tl l){
		tm := hd l;
		n := int (tm.offset / big RECLEN);
		if((p := findpic(n)) != nil)
			replyrec(tm, p);
		else if(encfirst < 0){
			if(e == nil || e == "idle")
				e = "vidcodec: the encoder stopped";
			srv.reply(ref Rmsg.Error(tm.tag, e));
		}else if(n < encnext)
			srv.reply(ref Rmsg.Error(tm.tag, "frame expired"));
		else
			still = tm :: still;
	}
	waiting = still;
}

readdata(tm: ref Tmsg.Read)
{
	for(l := pics; l != nil; l = tl l){
		p := hd l;
		if(tm.offset >= p.off && tm.offset < p.off + big len p.b){
			o := int (tm.offset - p.off);
			n := len p.b - o;
			if(n > tm.count)
				n = tm.count;
			srv.reply(ref Rmsg.Read(tm.tag, p.b[o:o+n]));
			return;
		}
	}
	if(tm.offset >= nextoff)
		srv.reply(ref Rmsg.Read(tm.tag, array[0] of byte));
	else
		srv.reply(ref Rmsg.Error(tm.tag, "frame expired"));
}

# a conversation of codec(3), started with cmd: its ctl and data
codec(cmd: string): (ref Sys->FD, ref Sys->FD, string)
{
	ctl := sys->open(codecdir + "/clone", Sys->ORDWR);
	if(ctl == nil)
		return (nil, nil, sys->sprint("%s/clone: %r", codecdir));
	b := array[32] of byte;
	n := sys->read(ctl, b, len b);
	if(n <= 0)
		return (nil, nil, sys->sprint("%s/clone: %r", codecdir));
	(nil, l) := sys->tokenize(string b[0:n], " \n");
	d := sys->open(codecdir + "/" + hd l + "/data", Sys->ORDWR);
	if(d == nil)
		return (nil, nil, sys->sprint("%s/%s/data: %r", codecdir, hd l));
	if(sys->fprint(ctl, "%s", cmd) < 0)
		return (nil, nil, sys->sprint("%s: %r", cmd));
	return (ctl, d, nil);
}

iskey(b: array of byte): int
{
	for(i := 0; i+3 < len b; i++)
		if(int b[i] == 0 && int b[i+1] == 0 && int b[i+2] == 1 && (int b[i+3] & 16r1F) == 5)
			return 1;
	return 0;
}

# the feed's frames from n on, in order, to the hardware; encread files
# each picture as it comes, numbered in order (a hardware encoder may
# hold a frame or two before its picture is out).  It stops when nothing
# has read a record for a while.
encoder(n, rate, kint: int)
{
	(ctl, cd, e) := codec(sys->sprint("encode h264 %d %d %d %d keyint %d", w, h, fps, rate, kint));
	if(e != nil){
		epics <-= (nil, e);
		return;
	}
	ff := sys->open(src + "/frame", Sys->OREAD);
	if(ff == nil){
		epics <-= (nil, sys->sprint("%s/frame: %r", src));
		return;
	}
	nums := chan[256] of int;
	why := chan[1] of string;
	spawn encread(cd, nums, why);
	f := array[framesize] of byte;
	for(;; n++){
		if(waiting == nil && sys->millisec() - lastread > IDLE){
			e = "idle";
			break;
		}
		got := 0;
		while(got < framesize){
			k := sys->pread(ff, f[got:], framesize - got, big n * big framesize + big got);
			if(k <= 0){
				e = sys->sprint("%r");
				if(k == 0)
					e = "the feed ended";
				break;
			}
			got += k;
		}
		if(got < framesize)
			break;
		nums <-= n;
		if(sys->write(cd, f, framesize) != framesize){
			e = sys->sprint("encode: %r");
			break;
		}
	}
	# the pictures still inside come out, then the reader ends with why
	why <-= e;
	sys->fprint(ctl, "eof");
}

encread(cd: ref Sys->FD, nums: chan of int, why: chan of string)
{
	pb := array[4*1024*1024] of byte;	# a picture is far smaller than this
	for(;;){
		k := sys->read(cd, pb, len pb);
		if(k <= 0){
			e := "the encoder ended";
			alt {
			e = <-why =>
				;
			* =>
				;
			}
			epics <-= (nil, e);
			return;
		}
		n := <-nums;
		p := array[k] of byte;
		p[0:] = pb[0:k];
		epics <-= (ref Pic(n, big 0, p, iskey(p)), nil);
	}
}

#
# The viewer's end
#

findfrm(n: int): ref Frm
{
	for(l := frms; l != nil; l = tl l)
		if((hd l).n == n)
			return hd l;
	return nil;
}

addfrm(f: ref Frm)
{
	frms = f :: frms;
	if(++nfrms > 8){
		k: list of ref Frm;
		i := 0;
		for(l := frms; l != nil && i < 8; l = tl l){
			k = hd l :: k;
			i++;
		}
		frms = nil;
		for(; k != nil; k = tl k)
			frms = hd k :: frms;
		nfrms = 8;
	}
}

readframe(tm: ref Tmsg.Read)
{
	n := int (tm.offset / big framesize);
	lastread = sys->millisec();
	if(n > wanted)
		wanted = n;
	if((f := findfrm(n)) != nil){
		replyframe(tm, f);
		return;
	}
	if(decnext < 0 || n > decnext + 2*fps){
		# none running, or far behind what is wanted: begin at n's key picture
		frms = nil;
		nfrms = 0;
		decnext = n;
		decgen++;
		spawn decoder(n, decgen);
	}else if(n < decnext){
		srv.reply(ref Rmsg.Error(tm.tag, "frame expired"));
		return;
	}
	waiting = tm :: waiting;
}

replyframe(tm: ref Tmsg.Read, f: ref Frm)
{
	o := int (tm.offset % big framesize);
	k := len f.b - o;
	if(k > tm.count)
		k = tm.count;
	srv.reply(ref Rmsg.Read(tm.tag, f.b[o:o+k]));
}

answerframes(e: string)
{
	still: list of ref Tmsg.Read;
	for(l := waiting; l != nil; l = tl l){
		tm := hd l;
		n := int (tm.offset / big framesize);
		if((f := findfrm(n)) != nil)
			replyframe(tm, f);
		else if(decnext < 0){
			if(e == nil || e == "idle")
				e = "vidcodec: the decoder stopped";
			srv.reply(ref Rmsg.Error(tm.tag, e));
		}else if(n < decnext && findfrm(n) == nil && oldestfrm() > n)
			srv.reply(ref Rmsg.Error(tm.tag, "frame expired"));
		else
			still = tm :: still;
	}
	waiting = still;
}

oldestfrm(): int
{
	o := -1;
	for(l := frms; l != nil; l = tl l)
		o = (hd l).n;
	return o;
}

# frame n's record: offset, length, key
record(n: int): (big, int, int, string)
{
	r := array[RECLEN] of byte;
	k := sys->pread(index, r, len r, big n * big RECLEN);
	if(k <= 0){
		if(k == 0)
			return (big 0, 0, 0, "vidcodec: no such frame");
		return (big 0, 0, 0, sys->sprint("%r"));
	}
	(nf, fl) := sys->tokenize(string r[0:k], " \n");
	if(nf != 3)
		return (big 0, 0, 0, "vidcodec: bad index record: " + string r[0:k]);
	return (big hd fl, int hd tl fl, int hd tl tl fl, nil);
}

# a picture: its record and its bytes
fetch(n: int, out: chan of (int, array of byte, int, string))
{
	(off, sz, key, e) := record(n);
	if(e != nil){
		out <-= (n, nil, 0, e);
		return;
	}
	if(sz <= 0 || sz > 16*1024*1024){
		out <-= (n, nil, 0, "vidcodec: bad picture length");
		return;
	}
	b := array[sz] of byte;
	(got, err) := parread->pread(data, b, off, WAYS);
	if(got != sz){
		if(err == nil)
			err = "vidcodec: short picture";
		out <-= (n, nil, 0, err);
		return;
	}
	out <-= (n, b, key, nil);
}

# decode from the key picture at or before n, in order, DEPTH fetched
# ahead, while frames are read
decoder(n, g: int)
{
	# the key picture: n's if it is one, else the nearest before it, else
	# the next after it (frames before that one are not to be had)
	k := -1;
	for(i := n; i >= 0 && i > n - 4*fps; i--){
		(nil, nil, key, e) := record(i);
		if(e != nil){
			if(i == n){
				dfrms <-= (g, nil, e);
				return;
			}
			break;	# older than the far end keeps
		}
		if(key){
			k = i;
			break;
		}
	}
	for(i = n+1; k < 0 && i <= n + 8*fps; i++){
		(nil, nil, key, e) := record(i);
		if(e != nil){
			dfrms <-= (g, nil, e);
			return;
		}
		if(key)
			k = i;
	}
	if(k < 0){
		dfrms <-= (g, nil, "vidcodec: no key picture near frame " + string n);
		return;
	}
	(ctl, cd, e) := codec(sys->sprint("decode h264 %d %d aligned", w, h));
	if(e != nil){
		dfrms <-= (g, nil, e);
		return;
	}
	nums := chan[256] of int;
	why := chan[1] of string;
	spawn decread(cd, nums, why, g);
	fetched := chan[DEPTH*2] of (int, array of byte, int, string);
	pending := array[DEPTH] of (int, array of byte, int, string);
	for(i = 0; i < DEPTH; i++){
		pending[i] = (-1, nil, 0, nil);
		spawn fetch(k+i, fetched);
	}
	for(next := k;; next++){
		if(g != decgen){
			e = "stale";
			break;
		}
		if(waiting == nil && sys->millisec() - lastread > IDLE){
			e = "idle";
			break;
		}
		# the next picture, from those fetched (out of order)
		(pn, pb, nil, pe) := pending[next % DEPTH];
		while(pn != next){
			(qn, qb, qk, qe) := <-fetched;
			pending[qn % DEPTH] = (qn, qb, qk, qe);
			(pn, pb, nil, pe) = pending[next % DEPTH];
		}
		if(pe != nil){
			e = pe;
			break;
		}
		spawn fetch(next+DEPTH, fetched);
		nums <-= next;
		if(sys->write(cd, pb, len pb) != len pb){
			e = sys->sprint("decode: %r");
			break;
		}
	}
	why <-= e;
	sys->fprint(ctl, "eof");
}

# the decoder's frames as they come, numbered in order (a hardware
# decoder may hold a picture or two)
decread(cd: ref Sys->FD, nums: chan of int, why: chan of string, g: int)
{
	f := array[framesize] of byte;
	for(;;){
		for(got := 0; got < framesize; ){
			r := sys->read(cd, f[got:], framesize - got);
			if(r <= 0){
				e := "the decoder ended";
				alt {
				e = <-why =>
					;
				* =>
					;
				}
				dfrms <-= (g, nil, e);
				return;
			}
			got += r;
		}
		n := <-nums;
		b := array[framesize] of byte;
		b[0:] = f;
		dfrms <-= (g, ref Frm(n, b), nil);
	}
}
