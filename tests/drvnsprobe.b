implement Drvnsprobe;

#
# What a class driver can name (drvns(2), #1437): makes its own name
# space the one init gives a driver for the USB device named, with the
# sinks given, and then tries to reach what a driver has no business
# with. One line each, for a test to read:
#
#	drvnsprobe ep3.0 /dev/keyboard /dev/consctl
#
#	HAS path		opened (or listed)
#	NOT path: error		could not be
#	LIST /usb/usb: names	what the bus looks like from here
#
# Not a _test: it needs a USB device and gives up its own name space.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "drvns.m";

Drvnsprobe: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

try(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		fd = sys->open(path, Sys->OWRITE);
	if(fd != nil)
		sys->print("HAS %s\n", path);
	else
		sys->print("NOT %s: %r\n", path);
}

ls(path: string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil){
		sys->print("NOT %s: %r\n", path);
		return;
	}
	s := "";
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			s += " " + d[i].name;
	}
	sys->print("LIST %s:%s\n", path, s);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	args = tl args;
	if(args == nil){
		sys->print("usage: drvnsprobe epN.M [sink ...]\n");
		return;
	}
	name := hd args;
	sinks := tl args;
	drvns := load Drvns Drvns->PATH;
	if(drvns == nil){
		sys->print("drvnsprobe: cannot load %s: %r\n", Drvns->PATH);
		return;
	}
	e := drvns->usb(name, sinks);
	if(e != nil){
		sys->print("drvnsprobe: %s\n", e);
		return;
	}
	sys->print("PROBE %s\n", name);
	ls("/");
	ls("/../..");
	ls("/usb/usb");
	ls("/dev");
	# its descriptors: nothing to read (init's were the console, and what
	# is typed there), output that cannot be read back
	buf := array[8] of byte;
	n := sys->read(sys->fildes(0), buf, len buf);
	if(n == 0)
		sys->print("FD0 eof\n");
	else
		sys->print("FD0 READS %d\n", n);
	if(sys->read(sys->fildes(1), buf, len buf) < 0 && sys->read(sys->fildes(2), buf, len buf) < 0)
		sys->print("FD12 noread\n");
	else
		sys->print("FD12 READS\n");
	try("/usb/usb/" + name + "/ctl");
	for(; sinks != nil; sinks = tl sinks)
		try(hd sinks);
	# what init has and a driver must not
	for(l := "/usb/usb/ctl" :: "/dev/cons" :: "/dev/sysctl" :: "/dev/sdcard" :: "/dev/keyboard" ::
	    "/dev/pointer" :: "/dev/random" :: "/n/dos" :: "/net/tcp/clone" :: "/net/ipifc/clone" ::
	    "/prog" :: "/tmp" :: "/chan" :: "/mnt/factotum" :: "/lib/sh/profile" ::
	    "#c/sysctl" :: "#c/keyboard" :: "#u/usb/ctl" :: "#u" :: "#l" :: "#I" :: "#p" :: "#S" ::
	    "#sfactotum" :: "#/" :: "#U" :: "#G" :: "#B/bootargs" :: nil; l != nil; l = tl l){
		# a sink asked for is the driver's own
		for(k := tl args; k != nil; k = tl k)
			if(hd k == hd l)
				break;
		if(k == nil)
			try(hd l);
	}
	sys->print("PROBE-DONE\n");
}
