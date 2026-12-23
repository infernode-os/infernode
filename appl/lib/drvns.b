implement Drvns;

#
# A hardware driver's name space (#1437).
#
# A class driver ran in init's own name space, with everything init
# has: a keyboard's driver could open the card, the network and every
# other device's endpoints, and what a device sends its driver is the
# device's to choose. A driver's name space is now its device and its
# sinks and nothing else, so that it holds no name for anything more
# to be done with:
#
#	/usb	#uN: device N's endpoints alone (usb(3)'s view)
#	/dis	the modules it loads
#	sinks	the files it feeds, each bound where the driver names it
#
# built by httpd(8)'s steps: a name space of its own, its descriptors
# down to the console's three, an empty environment, a directory made
# for it bound over /, and its devices given up (NODEVS: no '#' name
# but its own pipes and environment).
#

include "sys.m";
	sys: Sys;

include "drvns.m";

usb(name: string, sinks: list of string): string
{
	sys = load Sys Sys->PATH;

	# "ep3.0" is device 3
	nb := "";
	if(len name > 2 && name[0:2] == "ep")
		for(i := 2; i < len name && name[i] >= '0' && name[i] <= '9'; i++)
			nb[len nb] = name[i];
	if(nb == "")
		return "no device number in its name";
	if(sys->pctl(Sys->FORKNS|Sys->NEWENV|Sys->NEWFD, 0 :: 1 :: 2 :: nil) < 0)
		return sys->sprint("pctl: %r");
	# Its descriptors were init's: the console, open to read and write.
	# A driver reads nothing from it (what is typed there is the user's,
	# passwords included) and may only print: input is /dev/null, and
	# output a console opened to write alone.
	null := sys->open("/dev/null", Sys->OREAD);
	cons := sys->open("/dev/cons", Sys->OWRITE);
	if(null == nil || cons == nil)
		return sys->sprint("its descriptors: %r");
	if(sys->dup(null.fd, 0) < 0 || sys->dup(cons.fd, 1) < 0 || sys->dup(cons.fd, 2) < 0)
		return sys->sprint("its descriptors: %r");
	null = nil;
	cons = nil;
	root := "/tmp/usbns." + name;
	mkdir(root);
	mkdir(root + "/usb");
	mkdir(root + "/dis");
	if(sys->bind("#u" + nb, root + "/usb", Sys->MREPL) < 0)
		return sys->sprint("#u%s: %r", nb);
	if(sys->bind("/dis", root + "/dis", Sys->MREPL) < 0)
		return sys->sprint("/dis: %r");
	for(; sinks != nil; sinks = tl sinks){
		s := hd sinks;
		if(s == nil || s[0] != '/')
			return "sink " + s + " is not a full path";
		# its directories, and a file to bind the sink over
		for(j := 1; j < len s; j++)
			if(s[j] == '/')
				mkdir(root + s[0:j]);
		fd := sys->create(root + s, Sys->OREAD, 8r666);
		if(fd == nil && sys->stat(root + s).t0 < 0)
			return sys->sprint("%s: %r", root + s);
		fd = nil;
		if(sys->bind(s, root + s, Sys->MREPL) < 0)
			return sys->sprint("%s: %r", s);
	}
	if(sys->bind(root, "/", Sys->MREPL) < 0 || sys->chdir("/") < 0)
		return sys->sprint("%s as its root: %r", root);
	if(sys->pctl(Sys->NODEVS, nil) < 0)
		return sys->sprint("pctl: %r");
	return nil;
}

mkdir(d: string)
{
	if(sys->stat(d).t0 < 0)
		sys->create(d, Sys->OREAD, Sys->DMDIR|8r755);
}
