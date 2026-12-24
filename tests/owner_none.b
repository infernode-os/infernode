implement OwnerNone;

#
# owner_none: a tool call's confinement where the host owner's name is
# none, the name a confined process is given.
#
# Not a _test: it renames the host owner of the emulator it runs in
# (a write of none to /dev/hostowner, which makes the writer none too,
# as emu started from a host account named none is), so it has an
# emulator of its own: tests/host/owner_none_test.sh runs it.
#
#	owner_none		with the host owner as it is: the call is confined
#	owner_none none		with the host owner none: it is refused, saying why
#
# Each prints OK or FAIL lines; the host test reads them.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "nsconstruct.m";
	nsconstruct: NsConstruct;

OwnerNone: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return string buf[0:n];
}

mkdirp(path: string)
{
	(nil, f) := sys->tokenize(path, "/");
	p := "";
	for(; f != nil; f = tl f) {
		p += "/" + hd f;
		sys->create(p, Sys->OREAD, Sys->DMDIR|8r777);
	}
}

# what tools9p's worker does for a call given exec
confine(result: chan of string)
{
	sys->pctl(Sys->FORKNS|Sys->NEWPGRP, nil);
	mkdirp("/tmp/veltro/.ns");
	caps := ref NsConstruct->Capabilities(
		"exec" :: nil, nil, nil, nil, 0 :: 1 :: 2 :: nil,
		nil, 0, 0, -1, nil, nil, nil);
	err := nsconstruct->restricttoolns(caps);
	if(err != nil) {
		result <-= "refused: " + err;
		return;
	}
	# confined: what is it to the host owner's processes?
	result <-= "confined: user " + readfile("/dev/user");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	nsconstruct = load NsConstruct NsConstruct->PATH;
	if(nsconstruct == nil) {
		sys->print("FAIL cannot load nsconstruct: %r\n");
		return;
	}
	nsconstruct->init();

	none := 0;
	if(args != nil && tl args != nil && hd tl args == "none")
		none = 1;
	if(none) {
		fd := sys->open("/dev/hostowner", Sys->OWRITE);
		if(fd == nil || sys->fprint(fd, "none") < 0) {
			sys->print("FAIL cannot name the host owner none: %r\n");
			return;
		}
		fd = nil;
		if(readfile("/dev/hostowner") != "none" || readfile("/dev/user") != "none") {
			sys->print("FAIL host owner %s, user %s after the write\n",
				readfile("/dev/hostowner"), readfile("/dev/user"));
			return;
		}
	}
	owner := readfile("/dev/hostowner");

	result := chan of string;
	spawn confine(result);
	r := <-result;
	if(none) {
		if(len r > 8 && r[0:8] == "refused:" && contains(r, "host owner") && contains(r, "none"))
			sys->print("OK refused where the host owner is none\n");
		else
			sys->print("FAIL the host owner is none and the call was not refused for it: %s\n", r);
	} else {
		if(r == "confined: user none" && owner != "none")
			sys->print("OK confined as none where the host owner is %s\n", owner);
		else
			sys->print("FAIL the host owner is %s: %s\n", owner, r);
	}
	sys->print("DONE\n");
	# the shell that started this is no longer the host owner's, if it
	# was renamed: this process is, either way
	fd := sys->open("/dev/sysctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "halt");
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}
