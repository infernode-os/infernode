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
include "audit.m";
	audit: Audit;
include "venti.m";
include "ventiring.m";
	vr: Ventiring;
	Ring, Class, Key, Hold: import vr;

Ventikeys: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

path: string;
yes := 0;

usage()
{
	sys->fprint(sys->fildes(2), "usage: ventikeys [-f ring] init | recover | ls\n"+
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
		if(n != 0)
			usage();
		b := array[512] of byte;
		m := sys->read(sys->fildes(0), b, len b);
		if(m <= 0)
			fail("no recovery key on standard input");
		if((err = vr->recover(path, string b[0:m])) != nil)
			fail(err);
	"ls" =>
		if(n != 0)
			usage();
		ls();
	"class" =>
		if(n != 3)
			usage();
		setclass(hd args, days(hd tl args, 1), days(hd tl tl args, 0));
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
	(r, err) := vr->create(path);
	if(err != nil)
		fail(err);
	note("init", "ring=" + r.id);
	sys->print("%s\n", vr->recovery(r));
	sys->fprint(sys->fildes(2), "ventikeys: above is the ring's recovery key, shown this once: write it down.\n"+
		"Without it and %s, or factotum's keys and %s, nothing sealed can be read.\n", path, path);
}

ls()
{
	(r, err) := vr->open(path);
	if(err != nil)
		fail(err);
	t := vr->now();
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
		if(gone == nil)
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
