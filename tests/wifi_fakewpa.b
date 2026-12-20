implement Wpa;

#
# A stand-in for ip/wpa, for tests/host/wifi_auto_test.sh: bound over
# /dis/ip/wpa.dis in that test's name space, so that wifi(1)'s join has
# a supplicant to start with no radio.  Its module is named Wpa, as the
# real one's is, because that is how wifi(1) finds a supplicant running.
#
#	wpa -s essid ifc
#
# It says what the real one says first ("ifc: network 'essid'") and,
# unless the file ifc/hang exists, makes the interface's ifstats say it
# is associated to essid and says a group key is installed: what wifi(1)
# waits for.  With ifc/hang it joins nothing, as a supplicant still
# working on a network does.  Either way it then waits, as a supplicant
# does, until it is killed.  Not a test.
#

include "sys.m";
	sys: Sys;
include "draw.m";

Wpa: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr := sys->fildes(2);
	essid, ifc: string;
	for(args = tl args; args != nil; args = tl args){
		if(hd args == "-s" && tl args != nil){
			args = tl args;
			essid = hd args;
		}else
			ifc = hd args;
	}
	if(essid == nil || ifc == nil){
		sys->fprint(stderr, "usage: wpa -s essid ifc\n");
		raise "fail:usage";
	}
	sys->fprint(stderr, "wpa: %s: network %q\n", ifc, essid);
	if(sys->stat(ifc + "/hang").t0 < 0){
		fd := sys->create(ifc + "/ifstats", Sys->OWRITE, 8r666);
		if(fd != nil)
			sys->fprint(fd, "radio: present\nchannel: 5\nessid: %s\ncrypt: ccmp\nstatus: associated\n", essid);
		fd = nil;
		sys->fprint(stderr, "wpa: pairwise transmit key installed\nwpa: group key 1 installed\n");
	}
	for(;;)
		sys->sleep(60*1000);
}
