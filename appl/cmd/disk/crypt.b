implement Diskcryptcmd;

#
# disk/crypt: an encrypted volume served as a file (diskcrypt(4)).
#
#	disk/crypt [-R] [-r] [-k slot] [-t s] dev [dir]
#
# mounts on dir (default /n/crypt):
#
#	data	rw	the volume's data, in clear; the device holds it
#			under XTS-AES-256 (diskcrypt(2))
#	status	r	a line each: vol, device, size, unit, mode, slots,
#			kept, reads, writes
#
# Whoever may open data reads the volume: it is the user's alone
# (0600), and it is no file for an agent's name space.  The key is in
# this process and in no file.
#
# The other verbs change the header and serve nothing.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "keyring.m";
include "security.m";
	login: Login;
include "string.m";
	str: String;
include "daytime.m";
	daytime: Daytime;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator: import styxservers;
	nametree: Nametree;
	Tree: import nametree;
include "audit.m";
	audit: Audit;
include "keyslot.m";
	ks: Keyslot;
	Slot: import ks;
include "diskcrypt.m";
	dc: Diskcrypt;
	Header, Vol: import dc;

Diskcryptcmd: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

DEVICE: con "/mnt/2fa";
Qdir, Qdata, Qstatus: con iota;

# options, wherever a verb takes them
force := 0;		# -f: init on a device that is not empty
rdonly := 0;		# -R
recov := 0;		# -r: a recovery key on standard input
slotname: string;	# -k: the slot to open by
usepin := 0;		# -p: a new slot's device is given a PIN
wait := 60;		# -t: seconds a device is given

reads := big 0;
writes := big 0;

usage()
{
	sys->fprint(sys->fildes(2),
		"usage: disk/crypt [-R] [-r] [-k slot] [-t seconds] dev [dir]\n"+
		"       disk/crypt init [-f] dev\n"+
		"       disk/crypt ls dev\n"+
		"       disk/crypt slot add [-p] [-r] [-k slot] [-t seconds] dev name [2fadir]\n"+
		"       disk/crypt slot recovery [-r] [-k slot] dev name\n"+
		"       disk/crypt slot rm [-r] [-k slot] dev name\n"+
		"       disk/crypt keep [-r] [-k slot] dev\n"+
		"       disk/crypt forget dev\n");
	raise "fail:usage";
}

fail(s: string)
{
	sys->fprint(sys->fildes(2), "disk/crypt: %s\n", s);
	raise "fail:error";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	login = load Login Login->PATH;
	daytime = load Daytime Daytime->PATH;
	dc = load Diskcrypt Diskcrypt->PATH;
	ks = load Keyslot Keyslot->PATH;
	if(str == nil || login == nil || daytime == nil || dc == nil || ks == nil)
		fail(sprint("cannot load a module: %r"));
	if((err := dc->init()) != nil)
		fail(err);
	if((err = ks->init()) != nil)
		fail(err);
	audit = load Audit Audit->PATH;
	if(audit != nil)
		audit->init();

	args = tl args;
	if(args == nil)
		usage();
	verb := "";
	case hd args {
	"init" or "ls" or "keep" or "forget" =>
		verb = hd args;
		args = tl args;
	"slot" =>
		args = tl args;
		if(args == nil)
			usage();
		case hd args {
		"add" or "recovery" or "rm" =>
			verb = "slot " + hd args;
		* =>
			usage();
		}
		args = tl args;
	}
	args = opts(args, verb);

	case verb {
	"" =>
		if(len args < 1 || len args > 2)
			usage();
		dir := "/n/crypt";
		if(tl args != nil)
			dir = hd tl args;
		serve(hd args, dir);
	"init" =>
		if(len args != 1)
			usage();
		mkvol(hd args);
	"ls" =>
		if(len args != 1)
			usage();
		ls(hd args);
	"keep" =>
		if(len args != 1)
			usage();
		gate();
		(v, secret) := unlock(hd args, 1);
		if((err = dc->keep(v.hdr.id, secret)) != nil)
			fail(err);
		ks->clear(secret);
		note("keep", "vol=" + v.hdr.id);
	"forget" =>
		if(len args != 1)
			usage();
		(l, e) := dc->headers(hd args);
		if(e != nil)
			fail(e);
		if((err = dc->forget((hd l).id)) != nil)
			fail(err);
		note("forget", "vol=" + (hd l).id);
	"slot add" =>
		if(len args < 2 || len args > 3)
			usage();
		dir := DEVICE;
		if(tl tl args != nil)
			dir = hd tl tl args;
		gate();
		(v, secret) := unlock(hd args, 0);
		name := hd tl args;
		noslot(v, name);
		pin: string;
		if(usepin)
			pin = getpin(dir);
		sys->fprint(sys->fildes(2), "disk/crypt: waiting for %s, twice: to enrol and to try it\n", dir);
		(s, e) := ks->device(v.hdr.id, name, dir, secret, pin, wait*1000);
		if(e != nil)
			fail(e);
		addslot(v, secret, s);
	"slot recovery" =>
		if(len args != 2)
			usage();
		gate();
		(v, secret) := unlock(hd args, 0);
		noslot(v, hd tl args);
		(s, text, e) := ks->recovery(v.hdr.id, hd tl args, secret);
		if(e != nil)
			fail(e);
		addslot(v, secret, s);
		sys->print("%s\n", text);
	"slot rm" =>
		if(len args != 2)
			usage();
		gate();
		(v, secret) := unlock(hd args, 0);
		keep: list of ref Slot;
		for(l := v.hdr.slots; l != nil; l = tl l)
			if((hd l).name != hd tl args)
				keep = hd l :: keep;
		if(len keep == len v.hdr.slots)
			fail("no slot " + hd tl args);
		slots: list of ref Slot;
		for(; keep != nil; keep = tl keep)
			slots = hd keep :: slots;
		if((err = v.setslots(secret, slots)) != nil)
			fail(err);
		ks->clear(secret);
		note("slot-rm", "vol=" + v.hdr.id + " slot=" + val(hd tl args));
	}
}

opts(args: list of string, verb: string): list of string
{
	for(; args != nil && len hd args > 1 && (hd args)[0] == '-'; args = tl args)
		case hd args {
		"-f" =>
			if(verb != "init")
				usage();
			force = 1;
		"-R" =>
			if(verb != "")
				usage();
			rdonly = 1;
		"-r" =>
			recov = 1;
		"-p" =>
			if(verb != "slot add")
				usage();
			usepin = 1;
		"-k" =>
			args = tl args;
			if(args == nil)
				usage();
			slotname = hd args;
		"-t" =>
			args = tl args;
			if(args == nil)
				usage();
			(n, rest) := str->toint(hd args, 10);
			if(rest != nil || hd args == nil || len hd args > 4 || n < 1)
				fail(hd args + ": not a number of seconds from 1 to 9999");
			wait = n;
		* =>
			usage();
		}
	if((recov || slotname != nil) && (verb == "init" || verb == "ls" || verb == "forget"))
		usage();
	return args;
}

mkvol(dev: string)
{
	gate();
	(v, secret, texts, err) := dc->create(dev, force);
	if(err != nil){
		if(str->splitstrl(err, "not empty").t1 != nil)
			err += " (init -f writes over it)";
		fail(err);
	}
	ks->clear(secret);
	for(; texts != nil; texts = tl texts)
		sys->print("%s\n", hd texts);
	sys->fprint(sys->fildes(2), "disk/crypt: write both recovery keys down and keep them in two places: either opens %s.\n"+
		"Without one of them, or another slot, what is put there is lost.\n", dev);
	note("init", "vol=" + v.hdr.id + " dev=" + val(dev));
}

date(t: big): string
{
	tm := daytime->gmt(int t);
	return sprint("%.4d-%.2d-%.2d", tm.year+1900, tm.mon+1, tm.mday);
}

ls(dev: string)
{
	(l, err) := dc->headers(dev);
	if(err != nil)
		fail(err);
	h := hd l;
	kept := "no";
	if(dc->haskept(h.id))
		kept = "yes";
	sys->print("vol %s\nsize %bd\nunit %d\nkept %s\n", h.id, h.datalen, h.unit, kept);
	for(sl := h.slots; sl != nil; sl = tl sl){
		s := hd sl;
		what := "";
		if(s.kind == "device"){
			what = " " + q(s.dir);
			if(s.pin)
				what += " pin";
		}
		sys->print("slot %s %s made %s%s\n", q(s.name), s.kind, date(s.made), what);
	}
	if(tl l != nil && ((hd tl l).gen != h.gen || (hd tl l).check != h.check))
		sys->fprint(sys->fildes(2), "disk/crypt: %s: the two copies of its header differ; the next opening to write makes them the same\n", dev);
	else if(tl l == nil)
		sys->fprint(sys->fildes(2), "disk/crypt: %s: one copy of its header cannot be read; the next opening to write makes it again\n", dev);
}

# The volume opened, and its secret.  Nothing here is believed until
# open has checked the header with the secret a slot gave.  The secret
# kept in factotum is used unless a slot was asked for (or, for keep,
# always a slot: it is the proof that whoever asks may have it kept).
unlock(dev: string, nokept: int): (ref Vol, array of byte)
{
	(l, err) := dc->headers(dev);
	if(err != nil)
		fail(err);
	if(!recov && slotname == nil && !nokept){
		secret := dc->kept((hd l).id);
		if(secret != nil){
			(v, e) := dc->open(dev, secret, rdonly);
			if(e != nil)
				fail(e + " (the key kept in factotum; disk/crypt forget drops it)");
			return (v, secret);
		}
	}
	text: string;
	if(recov)
		text = readline();
	why := dev + " has no slot for a " + kindwanted();
	if(slotname != nil)
		why = dev + " has no slot " + slotname;
	pins: list of (string, string);
	wrong := 0;
	for(; l != nil; l = tl l){
		h := hd l;
    Slots:
		for(sl := h.slots; sl != nil; sl = tl sl){
			s := hd sl;
			if(slotname != nil && s.name != slotname)
				continue;
			secret: array of byte;
			e: string;
			if(recov){
				if(s.kind != "recovery")
					continue;
				(secret, e) = ks->recover(s, h.id, text);
				if(secret == nil && str->splitstrl(e, "not that recovery key").t1 != nil && ++wrong > 1)
					e = "that recovery key opens none of the slots of " + dev;
			}else{
				if(s.kind != "device")
					continue;
				pin: string;
				if(s.pin){
					for(p := pins; p != nil; p = tl p)
						if((hd p).t0 == s.dir)
							pin = (hd p).t1;
					if(pin == nil){
						pin = getpin(s.dir);
						pins = (s.dir, pin) :: pins;
					}
				}
				sys->fprint(sys->fildes(2), "disk/crypt: slot %s: waiting for %s\n", q(s.name), s.dir);
				(secret, e) = ks->open(s, h.id, pin, wait*1000);
			}
			if(secret != nil){
				(v, oe) := dc->open(dev, secret, rdonly);
				if(oe == nil){
					note("open", "vol=" + v.hdr.id + " slot=" + val(s.name));
					return (v, secret);
				}
				ks->clear(secret);
				e = oe;
			}
			why = e;
			# a device allows few wrong PINs before it locks, and the
			# next slot would be given the same one
			if(refusedpin(e))
				break Slots;
		}
	}
	fail(why);
	return (nil, nil);
}

kindwanted(): string
{
	if(recov)
		return "recovery key";
	return "device (a recovery key is read with -r)";
}

refusedpin(e: string): int
{
	for(l := "PIN_INVALID" :: "PIN_AUTH_INVALID" :: "PIN_BLOCKED" :: "PIN_AUTH_BLOCKED" :: "UV_BLOCKED" :: nil; l != nil; l = tl l)
		if(str->splitstrl(e, hd l).t1 != nil)
			return 1;
	return 0;
}

readline(): string
{
	b := array[512] of byte;
	n := sys->read(sys->fildes(0), b, len b);
	if(n <= 0)
		fail("no recovery key on standard input");
	s := string b[0:n];
	ks->clear(b);
	return s;
}

getpin(dir: string): string
{
	(b, err) := login->readsecret(sys->fildes(0), "PIN for " + dir + ": ");
	if(err != nil)
		fail(err);
	s := string b;
	login->zero(b);
	if(s == nil)
		fail("no PIN given");
	return s;
}

noslot(v: ref Vol, name: string)
{
	if(name == nil || len name > 64)
		fail("a slot's name is 1 to 64 characters");
	for(l := v.hdr.slots; l != nil; l = tl l)
		if((hd l).name == name)
			fail("there is a slot " + name + " already");
}

addslot(v: ref Vol, secret: array of byte, s: ref Slot)
{
	slots: list of ref Slot;
	for(l := v.hdr.slots; l != nil; l = tl l)
		slots = hd l :: slots;
	slots = s :: slots;
	r: list of ref Slot;
	for(; slots != nil; slots = tl slots)
		r = hd slots :: r;
	err := v.setslots(secret, r);
	ks->clear(secret);
	if(err != nil)
		fail(err);
	note("slot-add", "vol=" + v.hdr.id + " slot=" + val(s.name) + " kind=" + s.kind);
}

q(s: string): string
{
	return str->quoted(s :: nil);
}

val(s: string): string
{
	if(audit == nil)
		return s;
	return audit->value(s);
}

# Where auditing is required, nothing is changed that cannot be recorded.
gate()
{
	(ok, nil) := sys->stat(Audit->ONFILE);
	if(ok < 0)
		return;
	if(audit == nil || sys->open(Audit->LOGFILE, Sys->OWRITE) == nil)
		fail("auditing is required on this system but " + Audit->LOGFILE + " cannot be written");
}

note(event, msg: string)
{
	if(audit == nil)
		return;
	if(audit->log("diskcrypt", event, msg) < 0){
		(ok, nil) := sys->stat(Audit->ONFILE);
		if(ok >= 0)
			fail("done, but not recorded in the audit log: " + event + " " + msg);
	}
}

user(): string
{
	fd := sys->open("/dev/user", Sys->OREAD);
	b := array[128] of byte;
	n := 0;
	if(fd != nil)
		n = sys->read(fd, b, len b);
	if(n <= 0)
		return "none";
	return string b[0:n];
}

dirof(name: string, perm: int, path: int, length: big): Sys->Dir
{
	d := sys->zerodir;
	d.name = name;
	d.uid = d.gid = user();
	d.qid.path = big path;
	d.qid.qtype = Sys->QTFILE;
	if(perm & Sys->DMDIR)
		d.qid.qtype = Sys->QTDIR;
	d.mode = perm;
	d.length = length;
	return d;
}

serve(dev, dir: string)
{
	gate();
	(v, secret) := unlock(dev, 0);
	ks->clear(secret);

	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	nametree = load Nametree Nametree->PATH;
	if(styx == nil || styxservers == nil || nametree == nil)
		fail(sprint("cannot load a module: %r"));
	styx->init();
	styxservers->init(styx);
	nametree->init();

	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		fail(sprint("pipe: %r"));
	sync := chan of int;
	spawn server(v, p[1], sync);
	<-sync;
	p[1] = nil;
	if(sys->mount(p[0], nil, dir, Sys->MREPL, nil) < 0)
		fail(sprint("mount on %s: %r", dir));
}

server(v: ref Vol, fd: ref Sys->FD, sync: chan of int)
{
	# this process alone holds the key: none of the starter's files
	sys->pctl(Sys->NEWPGRP|Sys->FORKNS|Sys->NEWFD, fd.fd :: v.fd.fd :: 2 :: nil);
	fd = sys->fildes(fd.fd);
	v.fd = sys->fildes(v.fd.fd);
	(tree, treeop) := nametree->start();
	mode := 8r600;
	if(v.rdonly)
		mode = 8r400;
	tree.create(big Qdir, dirof(".", Sys->DMDIR|8r500, Qdir, big 0));
	tree.create(big Qdir, dirof("data", mode, Qdata, v.hdr.datalen));
	tree.create(big Qdir, dirof("status", 8r400, Qstatus, big 0));
	(tc, srv) := Styxserver.new(fd, Navigator.new(treeop), big Qdir);
	sync <-= 1;
	while((tmsg := <-tc) != nil)
		pick m := tmsg {
		Readerror =>
			tree.quit();
			return;
		Read =>
			c := srv.getfid(m.fid);
			if(c == nil || !c.isopen){
				srv.default(m);
				break;
			}
			case int c.path {
			Qdata =>
				n := m.count;
				if(n < 0 || n > srv.msize - Styx->IOHDRSZ)
					n = srv.msize - Styx->IOHDRSZ;
				b := array[n] of byte;
				n = v.read(b, n, m.offset);
				if(n < 0)
					srv.reply(ref Rmsg.Error(m.tag, sprint("%r")));
				else{
					reads++;
					srv.reply(ref Rmsg.Read(m.tag, b[0:n]));
				}
			Qstatus =>
				srv.reply(styxservers->readstr(m, status(v)));
			* =>
				srv.default(m);
			}
		Write =>
			c := srv.getfid(m.fid);
			if(c == nil || !c.isopen || int c.path != Qdata){
				srv.default(m);
				break;
			}
			n := v.write(m.data, len m.data, m.offset);
			if(n < 0)
				srv.reply(ref Rmsg.Error(m.tag, sprint("%r")));
			else{
				writes++;
				srv.reply(ref Rmsg.Write(m.tag, n));
			}
		Wstat =>
			# a wstat that changes nothing asks that what was written be on the device
			c := srv.getfid(m.fid);
			if(c != nil && int c.path == Qdata && nochange(m.stat)){
				sys->fwstat(v.fd, sys->nulldir);
				srv.reply(ref Rmsg.Wstat(m.tag));
			}else
				srv.default(m);
		* =>
			srv.default(tmsg);
		}
	tree.quit();
}

nochange(d: Sys->Dir): int
{
	n := sys->nulldir;
	return d.name == n.name && d.uid == n.uid && d.gid == n.gid && d.mode == n.mode &&
		d.mtime == n.mtime && d.length == n.length;
}

status(v: ref Vol): string
{
	mode := "rw";
	if(v.rdonly)
		mode = "ro";
	kept := "no";
	if(dc->haskept(v.hdr.id))
		kept = "yes";
	return sprint("vol %s\ndevice %s\nsize %bd\nunit %d\nmode %s\nslots %d\nkept %s\nreads %bd\nwrites %bd\n",
		v.hdr.id, q(v.dev), v.hdr.datalen, v.hdr.unit, mode, len v.hdr.slots, kept, reads, writes);
}
