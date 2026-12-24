implement Slowfactotum;

#
# slowfactotum ms user password - a factotum that answers a key's
# request late, for tests
#
# Serves /mnt/factotum/rpc in the caller's name space (a srv instance
# of its own bound over /mnt/factotum).  Any "start" is answered ok;
# the "read" after it is answered "ok user password" ms milliseconds
# later, as a factotum does that had to ask a person for the key
# (needkey).  Factotum->getuserpasswd then returns them.
#
# Not a test itself: tests/host/charon_signin_test.sh runs it, to have
# the page leave while Charon's signin waits for its key.
#

include "sys.m";
	sys: Sys;
include "draw.m";

Slowfactotum: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	if(len args != 4) {
		sys->fprint(sys->fildes(2), "usage: slowfactotum ms user password\n");
		raise "fail:usage";
	}
	ms := int hd tl args;
	answer := "ok " + hd tl tl args + " " + hd tl tl tl args;
	if(sys->bind("#sslowfactotum", "/mnt/factotum", Sys->MREPL) < 0) {
		sys->fprint(sys->fildes(2), "slowfactotum: bind: %r\n");
		raise "fail:bind";
	}
	fio := sys->file2chan("/mnt/factotum", "rpc");
	if(fio == nil) {
		sys->fprint(sys->fildes(2), "slowfactotum: file2chan: %r\n");
		raise "fail:file2chan";
	}
	spawn serve(fio, ms, answer);
}

serve(fio: ref Sys->FileIO, ms: int, answer: string)
{
	last: list of (int, string);	# by fid: the verb last written
	for(;;) alt {
	(nil, data, fid, wc) := <-fio.write =>
		if(wc == nil) {
			last = drop(last, fid);
			continue;
		}
		verb := string data;
		for(i := 0; i < len verb; i++)
			if(verb[i] == ' ')
				break;
		last = (fid, verb[0:i]) :: drop(last, fid);
		wc <-= (len data, nil);
	(nil, nil, fid, rc) := <-fio.read =>
		if(rc == nil)
			continue;
		v := "";
		for(l := last; l != nil; l = tl l)
			if((hd l).t0 == fid)
				v = (hd l).t1;
		if(v == "read")
			spawn late(rc, ms, answer);
		else
			rc <-= (array of byte "ok", nil);
	}
}

late(rc: Sys->Rread, ms: int, answer: string)
{
	sys->sleep(ms);
	rc <-= (array of byte answer, nil);
}

drop(l: list of (int, string), fid: int): list of (int, string)
{
	r: list of (int, string);
	for(; l != nil; l = tl l)
		if((hd l).t0 != fid)
			r = hd l :: r;
	return r;
}
