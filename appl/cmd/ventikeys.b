implement Ventikeys;

#
# ventikeys - the keys sealed venti archives are kept, held and
# destroyed by; ventikeys(8).  The ring and its file are ventiring(2)'s.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
include "string.m";
	str: String;
include "keyring.m";
include "security.m";
	login: Login;
include "audit.m";
	audit: Audit;
include "venti.m";
include "keyslot.m";
	ks: Keyslot;
	Slot: import ks;
include "ventiring.m";
	vr: Ventiring;
	Ring, Class, Key, Hold: import vr;

Ventikeys: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

path: string;
yes := 0;
wait := 60;	# seconds a device is given
openfor := 10;	# minutes a ring is left unlocked

DEVICE: con "/mnt/2fa";

usage()
{
	sys->fprint(sys->fildes(2), "usage: ventikeys [-f ring] init | ls | lock\n"+
		"       ventikeys [-f ring] recover [-m minutes]\n"+
		"       ventikeys [-f ring] unlock [-m minutes] [-t seconds] [slot]\n"+
		"       ventikeys [-f ring] slot\n"+
		"       ventikeys [-f ring] slot add [-p] [-t seconds] name [dir]\n"+
		"       ventikeys [-f ring] slot recovery name\n"+
		"       ventikeys [-f ring] slot rm name\n"+
		"       ventikeys [-f ring] class name perioddays keepdays\n"+
		"       ventikeys [-f ring] hold matter class|key\n"+
		"       ventikeys [-f ring] release matter\n"+
		"       ventikeys [-f ring] expire [-y]\n"+
		"       ventikeys [-f ring] destroy key ...\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	arg := load Arg Arg->PATH;
	vr = load Ventiring Ventiring->PATH;
	if(str == nil || arg == nil || vr == nil)
		fail(sprint("cannot load a module: %r"));
	if((err := vr->init()) != nil)
		fail(err);
	ks = load Keyslot Keyslot->PATH;
	login = load Login Login->PATH;
	if(ks == nil || login == nil)
		fail(sprint("cannot load a module: %r"));
	if((err = ks->init()) != nil)
		fail(err);
	audit = load Audit Audit->PATH;
	if(audit != nil)
		audit->init();

	arg->init(args);
	while((o := arg->opt()) != 0)
		case o {
		'f' =>
			path = arg->arg();
			if(path == nil)
				usage();
		* =>
			usage();
		}
	args = arg->argv();
	if(args == nil)
		usage();
	if(path == nil)
		path = vr->defpath();
	if(path == nil)
		fail("no ring: give -f ring, or set $ventikeys");
	verb := hd args;
	args = tl args;
	n := len args;
	case verb {
	"init" =>
		if(n != 0)
			usage();
		mkring();
	"recover" =>
		(args, nil) = opts(args, 0);
		if(args != nil)
			usage();
		b := array[512] of byte;
		m := sys->read(sys->fildes(0), b, len b);
		if(m <= 0)
			fail("no recovery key on standard input");
		recover(string b[0:m]);
	"unlock" =>
		(args, nil) = opts(args, 0);
		if(len args > 1)
			usage();
		unlock(args);
	"lock" =>
		if(n != 0)
			usage();
		(id, nil) := getslots();
		vr->lock(id, nil);
	"slot" =>
		slotcmd(args);
	"ls" =>
		if(n != 0)
			usage();
		ls();
	"class" =>
		if(n != 3)
			usage();
		setclass(hd args, days(hd tl args, 0), days(hd tl tl args, 0));
	"hold" =>
		if(n != 2)
			usage();
		hold(hd args, hd tl args);
	"release" =>
		if(n != 1)
			usage();
		release(hd args);
	"expire" =>
		if(n == 1 && hd args == "-y")
			yes = 1;
		else if(n != 0)
			usage();
		expire();
	"destroy" =>
		if(n == 0)
			usage();
		destroy(args);
	* =>
		usage();
	}
}

days(s: string, least: int): int
{
	(n, rest) := str->toint(s, 10);
	if(s == nil || rest != nil || len s > 6 || n < least || n > Ventiring->Maxdays)
		fail(sprint("%s: not a number of days from %d to %d", s, least, Ventiring->Maxdays));
	return n;
}

word(s: string)
{
	if(s == nil || len s > 128)
		fail("a name is 1 to 128 characters");
	for(i := 0; i < len s; i++)
		if(s[i] < ' ' || s[i] >= 16r7f && s[i] < 16ra0)
			fail("a name has no control characters");
}

mkring()
{
	gate();
	(r, texts, err) := vr->create(path);
	if(err != nil)
		fail(err);
	note("init", "ring=" + r.id);
	for(; texts != nil; texts = tl texts)
		sys->print("%s\n", hd texts);
	sys->fprint(sys->fildes(2), "ventikeys: above are the ring's two recovery keys, shown this once.\n"+
		"Write them down and keep them in two places: either opens %s.\n"+
		"Without one of them, or another slot, nothing archived in a period that has ended can be read.\n", path);
	tag := newtag();
	if((err = vr->hold(r, tag)) != nil)
		fail(err);
	leave(r.id, tag);
}

# What an unlocking is known by, so that its end is not a later one's.
newtag(): string
{
	return string vr->now() + "." + string sys->pctl(0, nil);
}

# The ring is locked again in openfor minutes, by a process that outlives
# this command and whatever started it.
leave(id, tag: string)
{
	sys->fprint(sys->fildes(2), "ventikeys: unlocked for %d minutes, or until ventikeys lock\n", openfor);
	c := chan of int;
	spawn relock(c, id, tag);
	<-c;
}

relock(c: chan of int, id, tag: string)
{
	sys->pctl(Sys->NEWPGRP|Sys->NEWFD, nil);
	c <-= 1;
	sys->sleep(openfor*60*1000);
	vr->lock(id, tag);
}

# -t seconds, -m minutes and, for a new slot, -p: what is left, and whether -p was there
opts(args: list of string, add: int): (list of string, int)
{
	pin := 0;
	for(; args != nil && len hd args > 1 && (hd args)[0] == '-'; args = tl args)
		case hd args {
		"-t" =>
			args = tl args;
			if(args == nil)
				usage();
			(n, rest) := str->toint(hd args, 10);
			if(rest != nil || hd args == nil || len hd args > 4 || n < 1)
				fail(hd args + ": not a number of seconds from 1 to 9999");
			wait = n;
		"-m" =>
			args = tl args;
			if(add || args == nil)
				usage();
			(n, rest) := str->toint(hd args, 10);
			if(rest != nil || hd args == nil || len hd args > 4 || n < 1 || n > 1440)
				fail(hd args + ": not a number of minutes from 1 to 1440");
			openfor = n;
		"-p" =>
			if(!add)
				usage();
			pin = 1;
		* =>
			usage();
		}
	return (args, pin);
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

getslots(): (string, list of ref Slot)
{
	(id, l, err) := vr->slots(path);
	if(err != nil)
		fail(err);
	return (id, l);
}

opened(id, name: string, secret: array of byte)
{
	tag := newtag();
	err := vr->unlock(path, secret, tag);
	ks->clear(secret);
	if(err != nil)
		fail(err);
	note("unlock", "ring=" + id + " slot=" + v(name));
	leave(id, tag);
}

# by whichever recovery key it is
recover(text: string)
{
	gate();
	(id, l) := getslots();
	err := path + " has no slot for a recovery key";
	n := 0;
	for(; l != nil; l = tl l){
		if((hd l).kind != "recovery")
			continue;
		(d, e) := ks->recover(hd l, id, text);
		if(d != nil){
			opened(id, (hd l).name, d);
			return;
		}
		err = e;
		if(str->splitstrl(e, "not that recovery key").t1 != nil && ++n > 1)
			err = "that recovery key opens none of the slots of " + path;
	}
	fail(err);
}

# by a device: the slot named, or each in turn
unlock(args: list of string)
{
	gate();
	(id, l) := getslots();
	err := "no slot for a device";
	if(args != nil)
		err = "no slot " + hd args + " for a device";
	err = path + " has " + err;
	pins: list of (string, string);
	for(; l != nil; l = tl l){
		s := hd l;
		if(s.kind != "device" || args != nil && s.name != hd args)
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
		sys->fprint(sys->fildes(2), "ventikeys: slot %s: waiting for %s\n", q(s.name), s.dir);
		(d, e) := ks->open(s, id, pin, wait*1000);
		if(d != nil){
			opened(id, s.name, d);
			return;
		}
		err = e;
		# a device allows few wrong PINs before it locks, and the next
		# slot would be given the same one
		if(refusedpin(e))
			break;
	}
	fail(err);
}

refusedpin(e: string): int
{
	for(l := "PIN_INVALID" :: "PIN_AUTH_INVALID" :: "PIN_BLOCKED" :: "PIN_AUTH_BLOCKED" :: "UV_BLOCKED" :: nil; l != nil; l = tl l)
		if(str->splitstrl(e, hd l).t1 != nil)
			return 1;
	return 0;
}

slotcmd(args: list of string)
{
	if(args == nil){
		(nil, l) := getslots();
		for(; l != nil; l = tl l)
			slotline(hd l);
		return;
	}
	verb := hd args;
	args = tl args;
	case verb {
	"add" =>
		usepin: int;
		(args, usepin) = opts(args, 1);
		if(len args < 1 || len args > 2)
			usage();
		dir := DEVICE;
		if(tl args != nil)
			dir = hd tl args;
		pin: string;
		if(usepin)
			pin = getpin(dir);
		# the ring is not held while a person is waited for
		r := openring();
		unlocked(r);
		noslot(r, hd args);
		sys->fprint(sys->fildes(2), "ventikeys: waiting for %s, twice: to enrol and to try it\n", dir);
		(s, err) := ks->device(r.id, hd args, dir, r.secret, pin, wait*1000);
		if(err != nil)
			fail(err);
		addslot(s);
	"recovery" =>
		if(len args != 1)
			usage();
		r := openring();
		unlocked(r);
		noslot(r, hd args);
		(s, text, err) := ks->recovery(r.id, hd args, r.secret);
		if(err != nil)
			fail(err);
		addslot(s);
		sys->print("%s\n", text);
	"rm" =>
		if(len args != 1)
			usage();
		r := change();
		keep: list of ref Slot;
		for(l := r.slots; l != nil; l = tl l)
			if((hd l).name != hd args)
				keep = hd l :: keep;
		if(len keep == len r.slots)
			stop(r, "no slot " + hd args);
		if(len keep < Keyslot->Least)
			stop(r, sprint("a ring keeps %d slots, so that losing one does not lose it: add another first", Keyslot->Least));
		r.slots = nil;
		for(; keep != nil; keep = tl keep)
			r.slots = hd keep :: r.slots;
		commit(r);
		note("slot-rm", "ring=" + r.id + " slot=" + v(hd args));
	* =>
		usage();
	}
}

unlocked(r: ref Ring)
{
	if(r.secret == nil)
		fail("a new slot needs the ring unlocked: ventikeys unlock, or ventikeys recover");
}

openring(): ref Ring
{
	gate();
	(r, err) := vr->open(path);
	if(err != nil)
		fail(err);
	return r;
}

noslot(r: ref Ring, name: string)
{
	for(l := r.slots; l != nil; l = tl l)
		if((hd l).name == name)
			stop(r, "there is a slot " + name + " already");
}

addslot(s: ref Slot)
{
	r := change();
	noslot(r, s.name);
	l: list of ref Slot;
	for(o := r.slots; o != nil; o = tl o)
		l = hd o :: l;
	l = s :: l;
	r.slots = nil;
	for(; l != nil; l = tl l)
		r.slots = hd l :: r.slots;
	commit(r);
	note("slot-add", "ring=" + r.id + " slot=" + v(s.name) + " kind=" + s.kind);
}

slotline(s: ref Slot)
{
	what := "";
	if(s.kind == "device"){
		what = " " + q(s.dir);
		if(s.pin)
			what += " pin";
	}
	sys->print("slot %s %s made %s%s\n", q(s.name), s.kind, vr->date(s.made), what);
}

ls()
{
	(r, err) := vr->open(path);
	if(err != nil)
		fail(err);
	t := vr->now();
	for(sl := r.slots; sl != nil; sl = tl sl)
		slotline(hd sl);
	for(cl := r.classes; cl != nil; cl = tl cl)
		sys->print("class %s period %d keep %d\n", q((hd cl).name), (hd cl).period, (hd cl).keep);
	for(kl := r.keys; kl != nil; kl = tl kl){
		k := hd kl;
		s := "live";
		if(k.destroyed != big 0)
			s = "destroyed " + vr->date(k.destroyed);
		else if(r.held(k) != nil)
			s = "held";
		else if(t >= k.until)
			s = "expired";
		if(k.local != nil)
			s += " local";
		sys->print("key %s %s from %s till %s until %s %s\n", k.id, q(k.class),
			vr->date(k.from), vr->date(k.till), vr->date(k.until), s);
	}
	for(hl := r.holds; hl != nil; hl = tl hl)
		sys->print("hold %s %s since %s\n", q((hd hl).matter), q((hd hl).target), vr->date((hd hl).when));
}

setclass(name: string, period, keep: int)
{
	word(name);
	r := change();
	c: ref Class;
	for(l := r.classes; l != nil; l = tl l)
		if((hd l).name == name)
			c = hd l;
	if(c == nil)
		r.classes = ref Class(name, period, keep) :: r.classes;
	else {
		c.period = period;
		c.keep = keep;
	}
	commit(r);
	note("class", sprint("class=%s period=%d keep=%d", v(name), period, keep));
}

hold(matter, target: string)
{
	word(matter);
	r := change();
	found := 0;
	for(cl := r.classes; cl != nil; cl = tl cl)
		if((hd cl).name == target)
			found = 1;
	for(kl := r.keys; kl != nil; kl = tl kl)
		if((hd kl).class == target || (hd kl).id == target){
			if((hd kl).id == target && (hd kl).destroyed != big 0)
				stop(r, "key " + target + " is destroyed already");
			found = 1;
		}
	if(!found)
		stop(r, "no class or key " + target);
	for(hl := r.holds; hl != nil; hl = tl hl)
		if((hd hl).matter == matter && (hd hl).target == target)
			stop(r, target + " is held for " + matter + " already");
	r.holds = ref Hold(matter, target, vr->now()) :: r.holds;
	commit(r);
	note("hold", "matter=" + v(matter) + " target=" + v(target));
}

release(matter: string)
{
	r := change();
	keep: list of ref Hold;
	n := 0;
	for(hl := r.holds; hl != nil; hl = tl hl)
		if((hd hl).matter == matter)
			n++;
		else
			keep = hd hl :: keep;
	if(n == 0)
		stop(r, "nothing is held for " + matter);
	r.holds = keep;
	commit(r);
	note("release", "matter=" + v(matter));
}

# what is past its time is listed; with -y it is destroyed
# whether this machine still opens a key whose period has ended
ended(r: ref Ring): int
{
	for(l := r.keys; l != nil; l = tl l)
		if((hd l).local != nil && vr->now() >= (hd l).till)
			return 1;
	return 0;
}

expire()
{
	r: ref Ring;
	err: string;
	if(yes)
		r = change();
	else {
		(r, err) = vr->open(path);
		if(err != nil)
			fail(err);
		# a change makes the machine forget those; they are not destroyed
		if(ended(r)){
			r = change();
			commit(r);
		}
	}
	t := vr->now();
	gone: list of ref Key;
	for(l := r.keys; l != nil; l = tl l){
		k := hd l;
		if(k.destroyed != big 0 || t < k.until || r.held(k) != nil)
			continue;
		if(yes && (err = r.destroy(k)) != nil)
			stop(r, err);
		gone = k :: gone;
	}
	if(yes){
		if(gone == nil && !ended(r))
			r.abandon();
		else
			commit(r);
	}
	for(; gone != nil; gone = tl gone)
		tell(hd gone, "expired");
}

destroy(ids: list of string)
{
	r := change();
	gone: list of ref Key;
	for(; ids != nil; ids = tl ids){
		k: ref Key;
		for(l := r.keys; l != nil; l = tl l)
			if((hd l).id == hd ids)
				k = hd l;
		if(k == nil)
			stop(r, "no key " + hd ids);
		if((err := r.destroy(k)) != nil)
			stop(r, err);
		gone = k :: gone;
	}
	commit(r);
	yes = 1;
	for(; gone != nil; gone = tl gone)
		tell(hd gone, "asked");
}

tell(k: ref Key, why: string)
{
	sys->print("%s %s until %s\n", k.id, q(k.class), vr->date(k.until));
	if(yes)
		note("destroy", "key=" + k.id + " class=" + v(k.class) + " until=" + vr->date(k.until) + " why=" + why);
}

change(): ref Ring
{
	gate();
	(r, err) := vr->change(path);
	if(err != nil)
		fail(err);
	return r;
}

commit(r: ref Ring)
{
	if((err := r.commit()) != nil)
		fail(err);
}

stop(r: ref Ring, s: string)
{
	r.abandon();
	fail(s);
}

q(s: string): string
{
	return str->quoted(s :: nil);
}

v(s: string): string
{
	if(audit == nil)
		return s;
	return audit->value(s);
}

# Where auditing is required, nothing is changed that cannot be recorded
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
	if(audit->log("ventikeys", event, msg) < 0){
		(ok, nil) := sys->stat(Audit->ONFILE);
		if(ok >= 0)
			fail("done, but not recorded in the audit log: " + event + " " + msg);
	}
}

fail(s: string)
{
	sys->fprint(sys->fildes(2), "ventikeys: %s\n", s);
	raise "fail:error";
}
