implement Wifi;

#
# wifi -- the wireless interface for a person or a program: what it is
# joined to, what is in range, joining another network, leaving.
#
#	wifi [-i ifc] status
#	wifi [-i ifc] scan [secs]
#	wifi [-i ifc] [-r] join essid		passphrase on standard input
#	wifi [-i ifc] -n [-f] join essid	an open network: no passphrase
#	wifi [-i ifc] leave
#	wifi [-i ifc] auto
#	wifi known
#	wifi forget essid
#
# Nothing here talks to the radio that the radio's driver does not
# already offer as files (ether4330's ctl, data and ifstats), and the
# protocol is ip/wpa's and ip/dhcp's: this composes them, as init's boot
# join does, so that a join can be made after boot, by Settings or by
# hand. The passphrase goes to factotum, as ip/wpa insists, from
# standard input and never from an argument (arguments are readable in
# /prog). A network factotum already holds a key for is joined with
# nothing on standard input; a passphrase given replaces the key held
# (a wrong one is put right by joining again). Where a key added is
# kept after this boot is factotum's business: its secstore when one
# is unlocked, said by its secstore file. known lists the networks
# factotum holds keys for; forget takes one's key out. -r also keeps
# the network in /n/dos/wifi, which init reads at boot, before anyone
# has logged in or unlocked anything, in the plain text that file has
# always held.
#
# A join to another network than the radio held drops the addresses
# the last one gave the interface and asks for a lease anew: the DHCP
# client kept the old address until its renewal went unanswered,
# rebinding was refused, and only then asked the new network -- hours,
# with a lease of a day. A join to the network the radio holds keeps
# its lease.
#
# auto joins, unless the radio is joined already or a supplicant is at
# work on a network that is in range, the strongest protected network
# in range factotum holds a key for, trying the next if one fails. The
# login runs it once secstore's keys are in factotum (lib/sh/session):
# without it a key kept in secstore joined nothing until a person asked.
#
# A network's name says nothing of who runs it: anyone in range can
# offer an open network under a name this machine holds a key for, and
# stronger.  So scan lists an open and a protected network of one name
# apart, and -n join of a name factotum holds a key for is refused
# unless -f says it is meant.  A name is 1 to 32 bytes with no control
# character in it: it becomes a line of scan's output, of /n/dos/wifi,
# and of the driver's ctl.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
include "sh.m";
include "string.m";
	str: String;

Wifi: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

ifc := "/net/ether1";
Wpalog: con "/tmp/wpa.log";
Dhcplog: con "/tmp/wifidhcp.log";
Wififile: con "/n/dos/wifi";
Factotum: con "/mnt/factotum/ctl";
Joinsecs: con 90;	# init's: one in-loop recovery by the supplicant, with margin


init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	arg := load Arg Arg->PATH;
	arg->init(argv);
	arg->setusage("wifi [-i ifc] status | scan [secs] | [-r|-n [-f]] join essid | leave | auto | known | forget essid");
	remember := 0;
	open := 0;
	force := 0;
	while((c := arg->opt()) != 0)
		case c {
		'i' =>	ifc = arg->earg();
		'r' =>	remember = 1;
		'n' =>	open = 1;
		'f' =>	force = 1;
		* =>	arg->usage();
		}
	argv = arg->argv();
	if(argv == nil)
		arg->usage();
	err: string;
	case hd argv {
	"join" or "known" or "forget" or "auto" =>
		err = havefactotum();
	}
	if(err != nil){
		sys->fprint(sys->fildes(2), "wifi: %s\n", err);
		raise "fail:" + err;
	}
	case hd argv {
	"status" =>
		err = status();
	"scan" =>
		secs := 6;
		if(tl argv != nil)
			secs = int hd tl argv;
		err = scan(secs);
	"join" =>
		if(tl argv == nil)
			arg->usage();
		essid := hd tl argv;
		for(l := tl tl argv; l != nil; l = tl l)
			essid += " " + hd l;	# a name may have blanks
		if(open && remember || force && !open)
			arg->usage();
		if((err = badessid(essid)) != nil)
			;
		else if(open)
			err = joinopen(essid, force);
		else
			err = join(essid, readline(sys->fildes(0)), remember);
	"leave" =>
		err = leave();
	"auto" =>
		err = auto();
	"known" =>
		for(k := known(); k != nil; k = tl k)
			sys->print("%s\n", hd k);
	"forget" =>
		if(tl argv == nil)
			arg->usage();
		essid := hd tl argv;
		for(l := tl tl argv; l != nil; l = tl l)
			essid += " " + hd l;
		if((err = badessid(essid)) == nil)
			err = forget(essid);
	* =>
		arg->usage();
	}
	if(err != nil){
		sys->fprint(sys->fildes(2), "wifi: %s\n", err);
		raise "fail:" + err;
	}
}

#
# A factotum at /mnt/factotum, where ip/wpa looks for the key: the
# login profile's on a hosted machine, the one osinit starts on a board.
# Where there is none there (a session that took no profile), the one
# posted as #sfactotum, bound here in a namespace of our own (the
# supplicant started below keeps it), or failing that one started here.
# Settings' Join said "/mnt/factotum/ctl does not exist" and did nothing.
#
havefactotum(): string
{
	if(sys->stat(Factotum).t0 >= 0)
		return nil;
	sys->pctl(Sys->FORKNS, nil);
	if(sys->stat("#sfactotum/ctl").t0 >= 0 && sys->bind("#sfactotum", "/mnt/factotum", Sys->MREPL) >= 0 &&
	   sys->stat(Factotum).t0 >= 0)
		return nil;
	fact := load Command "/dis/auth/factotum.dis";
	if(fact == nil)
		return sys->sprint("no factotum, and cannot load one: %r");
	fact->init(nil, "factotum" :: nil);
	if(sys->stat(Factotum).t0 < 0)
		return sys->sprint("no factotum at %s, and none would start: %r", Factotum);
	return nil;
}

#
# status: the driver's ifstats as "name value" lines a program can read
# without knowing the driver's wording, and the address IP has on it.
#
status(): string
{
	(st, ok) := slurp(ifc + "/ifstats");
	if(!ok)
		return sys->sprint("%s/ifstats: %r", ifc);
	for(l := lines(st); l != nil; l = tl l){
		(k, v) := keyval(hd l);
		case k {
		"status" or "essid" or "channel" or "rssi" or "rate" or "crypt" or "bssid" =>
			if(k == "rssi")
				k = "signal";
			sys->print("%s %s\n", k, v);
		}
	}
	a := address();
	if(a != nil)
		sys->print("address %s\n", a);
	return nil;
}

# "key: value" from ifstats; the value may have blanks (an essid)
keyval(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == ':'){
			v := s[i+1:];
			while(len v > 0 && (v[0] == ' ' || v[0] == '\t'))
				v = v[1:];
			return (s[0:i], v);
		}
	return (nil, nil);
}

#
# The first address of an IP interface bound to ifc. ipifc's status
# file: "device /net/ether1 maxtu ...", then a line per address,
# tab first.
#
address(): string
{
	net := "/net";
	for(i := len ifc - 1; i > 0; i--)
		if(ifc[i] == '/'){
			net = ifc[0:i];
			break;
		}
	(n, dir) := readdir(net + "/ipifc");
	for(j := 0; j < n; j++){
		nm := dir[j].name;
		if(nm == "clone" || nm == "stats")
			continue;
		(st, ok) := slurp(net + "/ipifc/" + nm + "/status");
		if(!ok)
			continue;
		ls := lines(st);
		if(ls == nil)
			continue;
		(nf, f) := sys->tokenize(hd ls, " \t");
		if(nf < 2 || hd f != "device" || hd tl f != ifc)
			continue;
		for(ls = tl ls; ls != nil; ls = tl ls){
			(na, a) := sys->tokenize(hd ls, " \t");
			if(na > 0 && hd a != "0.0.0.0" && hd a != "::")
				return hd a;
		}
	}
	return nil;
}

#
# scan: the radio sweeps the channels while a conversation on the
# interface has asked it to (netif's "scanbs"), and each base station
# heard is a line on that conversation's data file, as ether4330 prints
# it: bssid channel signal noise auth [essid]. The lines are gathered for secs
# seconds and given one per network, strongest first:
# signal channel security essid
#
Net: adt {
	essid:	string;
	signal:	int;
	channel:	int;
	auth:	string;
};

scan(secs: int): string
{
	(nets, err) := scannets(secs);
	if(err != nil)
		return err;
	for(; nets != nil; nets = tl nets){
		n := hd nets;
		sys->print("%d %d %s %s\n", n.signal, n.channel, n.auth, n.essid);
	}
	return nil;
}

# the networks heard in secs seconds, strongest first
scannets(secs: int): (list of ref Net, string)
{
	(cfd, dfd, err) := conversation();
	if(err != nil)
		return (nil, err);
	if(sys->fprint(cfd, "scanbs %d", secs) < 0)
		return (nil, sys->sprint("%s: scanbs: %r", ifc));
	# both helpers must be gone when this returns: either left behind
	# keeps standard output open, and whoever reads it (a backquote,
	# Settings' pipe) waits for an end that never comes
	lc := chan[64] of string;
	pidc := chan of int;
	spawn scanreader(dfd, lc, pidc);
	rpid := <-pidc;
	nets: list of ref Net;
	timer := chan[1] of int;
	spawn after(secs*1000 + 1000, timer, pidc);
	tpid := <-pidc;
loop:	for(;;) alt {
	ln := <-lc =>
		if(ln == nil)
			break loop;
		n := scanline(ln);
		if(n != nil)
			nets = merge(nets, n);
	<-timer =>
		break loop;
	}
	kill(rpid);
	kill(tpid);
	return (sortnets(nets), nil);
}

scanreader(dfd: ref Sys->FD, lc: chan of string, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	buf := array[8192] of byte;
	for(;;){
		n := sys->read(dfd, buf, len buf);
		if(n <= 0){
			lc <-= nil;
			return;
		}
		for(l := lines(string buf[0:n]); l != nil; l = tl l)
			lc <-= hd l;
	}
}

after(ms: int, c: chan of int, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	sys->sleep(ms);
	c <-= 1;
}

# ether4330's record: bssid channel signal noise auth [essid...]; an
# essid may have blanks. The noise floor was read as the signal, which
# put every network at 0 dBm (the radio reports no floor) and ranked
# them by nothing.
scanline(s: string): ref Net
{
	(nf, f) := sys->tokenize(s, " ");
	if(nf < 5)
		return nil;
	f = tl f;			# bssid
	ch := int hd f; f = tl f;
	rssi := int hd f; f = tl f;
	f = tl f;			# the noise floor
	auth := hd f; f = tl f;
	essid := "";
	for(; f != nil; f = tl f){
		if(essid != "")
			essid += " ";
		essid += hd f;
	}
	if(essid == "")
		return nil;		# a hidden network: nothing to join by name
	if(badessid(essid) != nil)
		return nil;		# no name: it could not be a line, or joined by one
	return ref Net(essid, rssi, ch, auth);
}

# One entry for a name and whether it is open, its strongest access
# point's.  It was one for a name: a stranger's open access point,
# stronger, under the name of a network this machine has a key for
# made that network's one row read "open", and joining the row
# associated in clear.
merge(l: list of ref Net, n: ref Net): list of ref Net
{
	for(p := l; p != nil; p = tl p)
		if((hd p).essid == n.essid && ((hd p).auth == "open") == (n.auth == "open")){
			if(n.signal > (hd p).signal)
				*hd p = *n;
			return l;
		}
	return n :: l;
}

sortnets(l: list of ref Net): list of ref Net
{
	a := array[len l] of ref Net;
	for(i := 0; l != nil; l = tl l)
		a[i++] = hd l;
	for(i = 1; i < len a; i++)
		for(j := i; j > 0 && a[j].signal > a[j-1].signal; j--)
			(a[j], a[j-1]) = (a[j-1], a[j]);
	r: list of ref Net;
	for(i = len a - 1; i >= 0; i--)
		r = a[i] :: r;
	return r;
}

conversation(): (ref Sys->FD, ref Sys->FD, string)
{
	cfd := sys->open(ifc + "/clone", Sys->ORDWR);
	if(cfd == nil)
		return (nil, nil, sys->sprint("%s/clone: %r", ifc));
	buf := array[32] of byte;
	n := sys->read(cfd, buf, len buf);
	if(n <= 0)
		return (nil, nil, sys->sprint("%s/clone: no conversation", ifc));
	(nw, w) := sys->tokenize(string buf[0:n], " \t\n");
	if(nw < 1)
		return (nil, nil, sys->sprint("%s/clone: no conversation", ifc));
	dfd := sys->open(ifc + "/" + hd w + "/data", Sys->OREAD);
	if(dfd == nil)
		return (nil, nil, sys->sprint("%s/%s/data: %r", ifc, hd w));
	return (cfd, dfd, nil);
}

#
# join: the passphrase to factotum, the supplicant running for the new
# network (one at a time: two on one radio re-associate over each other
# and neither finishes, as init found), its "group key" awaited, and an
# address asked for if IP has none on the interface.
#
join(essid, pass: string, remember: int): string
{
	fd := sys->open(Factotum, Sys->ORDWR);
	if(fd == nil)
		return sys->sprint("%s: %r (factotum is where ip/wpa takes the key from)", Factotum);
	if(pass == nil){
		if(!holds(essid))
			return sys->sprint("no passphrase on standard input, and factotum holds no key for %q", essid);
		if(remember)
			return "-r needs the passphrase on standard input: factotum does not give its keys back";
	}else{
		# 802.11i: 8 to 63 characters, or the 64 hex digits of the key itself
		nb := len array of byte pass;
		if(nb < 8 || nb > 64 || nb == 64 && !ishex(pass))
			return "a WPA passphrase is 8 to 63 characters (or 64 hex digits)";
		# one key a network: the one given replaces what was held
		sys->fprint(fd, "delkey proto=wpapsk essid=%q", essid);
		if(sys->fprint(fd, "key proto=wpapsk role=client essid=%q !password=%q", essid, pass) < 0)
			return sys->sprint("factotum refused the key: %r");
	}
	fd = nil;
	if(remember){
		err := keep(essid, pass);
		if(err != nil)
			sys->fprint(sys->fildes(2), "wifi: not remembered: %s\n", err);
	}
	pass = nil;

	# from nothing: the supplicant stopped AND the radio off the
	# network. Stopping the supplicant alone (boot's, joined) left
	# the radio associated, and the new one's join over that live
	# association was refused for its group cipher and then failed
	# "join error". After a leave, joins went through every time.
	was := holding();
	stopwpa();
	if((lfd := sys->open(ifc + "/clone", Sys->OWRITE)) != nil)
		sys->fprint(lfd, "leave");
	lfd = nil;
	wpa := load Command "/dis/ip/wpa.dis";
	if(wpa == nil)
		return sys->sprint("cannot load ip/wpa: %r");
	sys->remove(Wpalog);
	pidc := chan of int;
	spawn wparun(wpa, essid, pidc);
	<-pidc;
	for(s := 0; s < Joinsecs; s++){
		sys->sleep(1000);
		if(keyed())
			break;
	}
	if(!keyed())
		return sys->sprint("%s did not authenticate in %d s; the supplicant keeps trying (%s)", essid, Joinsecs, Wpalog);
	sys->print("joined %s\n", essid);
	if(was != essid)
		dropaddress();
	if(address() == nil){
		err := dhcp();
		if(err != nil)
			return err;
		for(s = 0; s < 30 && address() == nil; s++)
			sys->sleep(1000);
	}
	a := address();
	if(a == nil)
		return "joined, but no address yet; ip/dhcp keeps asking";
	sys->print("address %s\n", a);
	return nil;
}

# an open network: no supplicant, the driver told no encryption and the
# name, its association awaited, then an address as for any other
joinopen(essid: string, force: int): string
{
	# A name there is a key for is a protected network's.  One offered
	# open under it is another network, whoever runs it.
	if(!force && holds(essid))
		return sys->sprint("factotum holds a key for %q: an open network of that name is not the one that key is for (another's, or an imitation). -n -f joins it all the same; wifi forget drops the key", essid);
	was := holding();
	stopwpa();
	(cfd, nil, err) := conversation();
	if(err != nil)
		return err;
	if(sys->fprint(cfd, "crypt off") < 0)
		return sys->sprint("crypt off: %r");
	if(sys->fprint(cfd, "essid %q", essid) < 0)
		return sys->sprint("essid %q: %r", essid);
	for(s := 0; s < 30 && !associated(essid); s++)
		sys->sleep(1000);
	if(!associated(essid))
		return sys->sprint("%s did not associate in 30 s", essid);
	sys->print("joined %s\n", essid);
	if(was != essid)
		dropaddress();
	if(address() == nil){
		err = dhcp();
		if(err != nil)
			return err;
		for(s = 0; s < 30 && address() == nil; s++)
			sys->sleep(1000);
	}
	a := address();
	if(a == nil)
		return "joined, but no address yet; ip/dhcp keeps asking";
	sys->print("address %s\n", a);
	return nil;
}

# the network the radio is joined to, or nil
holding(): string
{
	(st, nil) := slurp(ifc + "/ifstats");
	e, stat: string;
	for(l := lines(st); l != nil; l = tl l){
		(k, v) := keyval(hd l);
		if(k == "essid")
			e = v;
		else if(k == "status")
			stat = v;
	}
	if(stat != "associated" || e == "")
		return nil;
	return e;
}

#
# The IP interfaces on ifc unbound, which takes their addresses and
# routes with them, and the DHCP clients keeping their leases stopped:
# each holds its interface's ctl open for as long as it runs (ip/dhcp),
# init's and an earlier join's alike, so a Prog with that ctl among its
# files is one. Only those are killed, not their groups: a client run
# from a shell would take the shell.
#
dropaddress()
{
	net := netdir();
	ifcs: list of string;
	(n, dir) := readdir(net + "/ipifc");
	for(i := 0; i < n; i++){
		nm := dir[i].name;
		if(nm == "clone" || nm == "stats")
			continue;
		(st, ok) := slurp(net + "/ipifc/" + nm + "/status");
		if(!ok)
			continue;
		(nf, f) := sys->tokenize(st, " \t\n");
		if(nf >= 2 && hd f == "device" && hd tl f == ifc)
			ifcs = nm :: ifcs;
	}
	if(ifcs == nil)
		return;
	for(l := ifcs; l != nil; l = tl l){
		fd := sys->open(net + "/ipifc/" + hd l + "/ctl", Sys->OWRITE);
		if(fd != nil && sys->fprint(fd, "unbind") >= 0)
			sys->print("dropped the last network's address on %s/ipifc/%s\n", net, hd l);
		fd = nil;
	}
	me := string sys->pctl(0, nil);
	(n, dir) = readdir("/prog");
	for(i = 0; i < n; i++){
		pid := dir[i].name;
		if(pid == me)
			continue;
		(fds, ok) := slurp("/prog/" + pid + "/fd");
		if(!ok)
			continue;
		for(fl := lines(fds); fl != nil; fl = tl fl)
			if(holdsctl(hd fl, ifcs)){
				kill(int pid);
				break;
			}
	}
}

# a line of /prog/n/fd naming the ctl of one of the interfaces numbered
holdsctl(ln: string, ifcs: list of string): int
{
	for(; ifcs != nil; ifcs = tl ifcs){
		t := "/ipifc/" + hd ifcs + "/ctl";
		if(len ln >= len t && ln[len ln - len t:] == t)
			return 1;
	}
	return 0;
}

# the directory holding ifc: /net for /net/ether1
netdir(): string
{
	for(i := len ifc - 1; i > 0; i--)
		if(ifc[i] == '/')
			return ifc[0:i];
	return "/net";
}

#
# auto: nothing if the radio is joined, or a supplicant is at work on a
# network in range (init's boot join for the card's network, say: a
# second supplicant on one radio and neither finishes); otherwise the
# strongest protected network in range factotum holds a key for, then
# the next if that fails. An open network is never chosen: anyone can
# offer one under any name.
#
auto(): string
{
	if(sys->stat(ifc + "/clone").t0 < 0)
		return sys->sprint("%s: no radio: %r", ifc);
	if((h := holding()) != nil){
		sys->print("joined %s already\n", h);
		return nil;
	}
	kn := known();
	if(kn == nil){
		sys->print("no network known: factotum holds no Wi-Fi key\n");
		return nil;
	}
	(nets, err) := scannets(6);
	if(err != nil)
		return err;
	busy := joining();
	if(busy != nil)
		for(l := nets; l != nil; l = tl l)
			if((hd l).essid == busy && (hd l).auth != "open"){
				sys->print("leaving %s to the supplicant joining it\n", busy);
				return nil;
			}
	tried := 0;
	last: string;
	for(; nets != nil; nets = tl nets){
		n := hd nets;
		if(n.auth == "open" || !member(n.essid, kn))
			continue;
		# a join made while this scanned or joined has the radio; one
		# this made that did not authenticate may have left it
		# associated to the network it tried, which is no other's
		if((h = holding()) != nil && h != last){
			sys->print("joined %s meanwhile\n", h);
			return nil;
		}
		last = n.essid;
		sys->print("joining %s (signal %d)\n", n.essid, n.signal);
		tried++;
		if((err = join(n.essid, nil, 0)) == nil)
			return nil;
		sys->print("%s: %s\n", n.essid, err);
	}
	if(tried)
		return "no known network in range would join";
	sys->print("no known network in range\n");
	return nil;
}

# the network a running supplicant is joining, from its log, or nil
joining(): string
{
	if(!supplicant())
		return nil;
	(log, nil) := slurp(Wpalog);
	r: string;
	for(l := lines(log); l != nil; l = tl l){
		ln := hd l;
		for(i := 0; i + 10 <= len ln; i++)
			if(ln[i:i+10] == ": network "){
				r = ln[i+10:];
				break;
			}
	}
	# as wpa prints it, %q: quoted when it has a blank
	u := str->unquoted(r);
	if(u == nil)
		return nil;
	return hd u;
}

# a Prog whose module is ip/wpa's
supplicant(): int
{
	(n, dir) := readdir("/prog");
	for(i := 0; i < n; i++){
		(st, ok) := slurp("/prog/" + dir[i].name + "/status");
		if(!ok)
			continue;
		for((nil, f) := sys->tokenize(st, " \t\n"); f != nil; f = tl f)
			if(hd f == "Wpa" || hd f == "Wpa[$Sys]")
				return 1;
	}
	return 0;
}

associated(essid: string): int
{
	(st, nil) := slurp(ifc + "/ifstats");
	e, stat: string;
	for(l := lines(st); l != nil; l = tl l){
		(k, v) := keyval(hd l);
		if(k == "essid")
			e = v;
		else if(k == "status")
			stat = v;
	}
	return e == essid && stat == "associated";
}

wparun(wpa: Command, essid: string, pidc: chan of int)
{
	sys->pctl(Sys->NEWPGRP|Sys->FORKFD, nil);
	pidc <-= sys->pctl(0, nil);
	detach(Wpalog, nil);
	wpa->init(nil, "wpa" :: "-s" :: essid :: ifc :: nil);
}

#
# What outlives this command -- the supplicant, the DHCP client -- gets
# descriptors of its own: /dev/null in and out, its errors to a log. It
# had copies of this command's, so a caller reading this command's
# output to its end (Settings' Join) never saw the end, said "no answer
# from wifi" and left the panel waiting, though the join had worked.
# Nor does this module keep an FD of its own (it had stderr): an FD holds
# the descriptor group it came from, and the supplicant runs on in this
# module, so a global FD kept this command's group, and the pipe in it,
# alive as long as the supplicant ran.
#
detach(log: string, keep: list of int)
{
	null := sys->open("/dev/null", Sys->ORDWR);
	if(null != nil){
		sys->dup(null.fd, 0);
		sys->dup(null.fd, 1);
		sys->dup(null.fd, 2);
	}
	fd := sys->create(log, Sys->OWRITE, 8r600);
	if(fd != nil)
		sys->dup(fd.fd, 2);
	null = fd = nil;
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: keep);
}

keyed(): int
{
	(log, nil) := slurp(Wpalog);
	for(i := 0; i + 9 <= len log; i++)
		if(log[i:i+9] == "group key")
			return 1;
	return 0;
}

# the supplicants running: Progs whose module is ip/wpa's
stopwpa()
{
	(n, dir) := readdir("/prog");
	for(i := 0; i < n; i++){
		(st, ok) := slurp("/prog/" + dir[i].name + "/status");
		if(!ok)
			continue;
		(nf, f) := sys->tokenize(st, " \t\n");
		for(; f != nil; f = tl f)
			if(hd f == "Wpa" || hd f == "Wpa[$Sys]"){
				fd := sys->open("/prog/" + dir[i].name + "/ctl", Sys->OWRITE);
				if(fd != nil)
					sys->fprint(fd, "kill");
				break;
			}
		nf = 0;
	}
}

# an IP interface on ifc and ip/dhcp -m keeping its lease, as init's does
dhcp(): string
{
	net := "/net";
	for(i := len ifc - 1; i > 0; i--)
		if(ifc[i] == '/'){
			net = ifc[0:i];
			break;
		}
	c := sys->open(net + "/ipifc/clone", Sys->ORDWR);
	if(c == nil)
		return sys->sprint("%s/ipifc/clone: %r", net);
	buf := array[32] of byte;
	n := sys->read(c, buf, len buf);
	if(n <= 0)
		return "ipifc clone gave no number";
	ifcno := trim(string buf[0:n]);
	if(sys->fprint(c, "bind ether %s", ifc) < 0)
		return sys->sprint("bind ether %s: %r", ifc);
	d := load Command "/dis/ip/dhcp.dis";
	if(d == nil)
		return sys->sprint("cannot load ip/dhcp: %r");
	spawn dhcprun(d, net + "/ipifc/" + ifcno, c);
	return nil;
}

# The IP interface's ctl stays open while the lease is kept: closing it
# takes the interface away. It is held here by its number in this
# process's own group, not as the caller's FD, which would keep the
# caller's whole group -- its output among it -- for as long as this runs.
dhcprun(d: Command, ifcdir: string, c: ref Sys->FD)
{
	sys->pctl(Sys->NEWPGRP|Sys->FORKFD, nil);
	n := c.fd;
	c = nil;
	detach(Dhcplog, n :: nil);
	ctl := sys->fildes(n);
	d->init(nil, "dhcp" :: "-m" :: ifcdir :: nil);
	ctl = nil;	# held until the client ends
}

leave(): string
{
	stopwpa();
	# and off the network: the supplicant gone, the radio stayed
	# associated and holding the name, and the next join failed
	fd := sys->open(ifc + "/clone", Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("%s/clone: %r", ifc);
	if(sys->fprint(fd, "leave") < 0)
		return sys->sprint("leave: %r");
	sys->print("left\n");
	return nil;
}

# the networks factotum holds a wpapsk key for, as its ctl lists them
known(): list of string
{
	(txt, ok) := slurp(Factotum);
	if(!ok)
		return nil;
	r: list of string;
	for(l := lines(txt); l != nil; l = tl l){
		wpa := 0;
		essid := "";
		for(f := str->unquoted(hd l); f != nil; f = tl f){
			a := hd f;
			if(a == "proto=wpapsk")
				wpa = 1;
			else if(len a > 6 && a[0:6] == "essid=")
				essid = a[6:];
		}
		if(wpa && essid != "" && !member(essid, r))
			r = essid :: r;
	}
	# in factotum's order
	o: list of string;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

member(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

ishex(s: string): int
{
	for(i := 0; i < len s; i++){
		c := s[i];
		if(!(c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F'))
			return 0;
	}
	return 1;
}

holds(essid: string): int
{
	return member(essid, known());
}

# a network's key out of factotum, and out of /n/dos/wifi if that names it
forget(essid: string): string
{
	fd := sys->open(Factotum, Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("%s: %r", Factotum);
	had := sys->fprint(fd, "delkey proto=wpapsk essid=%q", essid) >= 0;
	(txt, ok) := slurp(Wififile);
	if(ok){
		for(l := lines(txt); l != nil; l = tl l){
			ln := hd l;
			if(len ln > 6 && ln[0:6] == "essid "){
				n := ln[6:];
				while(len n > 0 && (n[0] == ' ' || n[0] == '\t'))
					n = n[1:];
				if(trim(n) == essid){
					if(sys->remove(Wififile) < 0)
						return sys->sprint("%s: %r", Wififile);
					had = 1;
				}
			}
		}
	}
	if(!had)
		return sys->sprint("no key for %q", essid);
	sys->print("forgot %s\n", essid);
	return nil;
}

# /n/dos/wifi, as init reads it: "essid <name>" and "password <rest of line>"
keep(essid, pass: string): string
{
	# each is a line of the file: a line break in one was the lines after it
	if(badessid(essid) != nil || ctlchar(pass))
		return "a name or passphrase with a control character in it is not kept";
	fd := sys->create(Wififile, Sys->OWRITE, 8r600);
	if(fd == nil)
		return sys->sprint("%s: %r", Wififile);
	if(sys->fprint(fd, "essid %s\npassword %s\n", essid, pass) < 0)
		return sys->sprint("%s: %r", Wififile);
	return nil;
}

ctlchar(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] < ' ' || s[i] == 16r7f)
			return 1;
	return 0;
}

# why a name is no network's, or nil: 802.11's 1 to 32 bytes, and no
# control character (it is a line here and there)
badessid(essid: string): string
{
	n := len array of byte essid;
	if(n < 1 || n > 32)
		return "a network's name is 1 to 32 bytes";
	if(ctlchar(essid))
		return "a network's name has no control character in it";
	return nil;
}

kill(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

readline(fd: ref Sys->FD): string
{
	# bytes, then the line as UTF-8: a passphrase may be in any script
	b := array[1024] of byte;
	n := 0;
	one := array[1] of byte;
	while(n < len b && sys->read(fd, one, 1) == 1){
		if(one[0] == byte '\n')
			break;
		b[n++] = one[0];
	}
	s := string b[0:n];
	for(i := 0; i < n; i++)
		b[i] = byte 0;
	if(len s > 0 && s[len s - 1] == '\r')
		s = s[0:len s - 1];
	if(s == "")
		return nil;
	return s;
}

readdir(d: string): (int, array of Sys->Dir)
{
	fd := sys->open(d, Sys->OREAD);
	if(fd == nil)
		return (0, nil);
	all: array of Sys->Dir;
	for(;;){
		(n, a) := sys->dirread(fd);
		if(n <= 0)
			break;
		b := array[len all + n] of Sys->Dir;
		b[0:] = all;
		b[len all:] = a[0:n];
		all = b;
	}
	return (len all, all);
}

slurp(f: string): (string, int)
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return (nil, 0);
	s := "";
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		s += string buf[0:n];
	return (s, 1);
}

lines(s: string): list of string
{
	(nil, l) := sys->tokenize(s, "\n");
	return l;
}

trim(s: string): string
{
	while(len s > 0 && (s[len s-1] == '\n' || s[len s-1] == ' '))
		s = s[0:len s-1];
	return s;
}
