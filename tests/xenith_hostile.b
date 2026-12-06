implement XenithHostile;

#
# Files that misbehave, for tools/xenith-fuzz to have Xenith open, look
# at, Get, Put and Edit: each answers its reads and writes as some real
# file does that is not a disk file -- a device's, a server's stream, a
# pipe -- at its worst. Xenith froze for good on one (a theme's event
# file, which answers a read at the next switch).
#
#	xenith_hostile dir
#
# dir (made if it is not there) gets, through file2chan(2) with #s
# bound before it, each with a stat of length 0:
#
#	never	reads and writes never answered
#	slow	a line a read, after up to 2s; never an end
#	late	a few lines after 3s, then its end
#	endless	as much as asked, at once, for ever
#	eof	a few lines at once, then its end, as most devices' files
#	refuse	every read and write an error
#	garbage	4K of random bytes (NULs, bad UTF-8), then its end
#	never.pdf	as never, with a document's name
#	slow.md	as slow, with Markdown's name
#
# and dir/pipe, a pipe (#|) whose other end nothing opens: its data1 is
# read and never answered. Writes to slow, late, endless, eof and garbage
# are taken (slow's after up to 2s). Run it in the name space Xenith is
# started in, before it: the servers go on after it returns.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "rand.m";
	rand: Rand;

XenithHostile: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

Never, Slow, Late, Endless, Eof, Refuse, Garbage: con iota;

files := array[] of {
	("never", Never), ("slow", Slow), ("late", Late), ("endless", Endless),
	("eof", Eof), ("refuse", Refuse), ("garbage", Garbage),
	("never.pdf", Never), ("slow.md", Slow),
};

held: list of Sys->Rread;	# never's reads, kept so nothing answers them
heldw: list of Sys->Rwrite;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	rand = load Rand Rand->PATH;
	rand->init(sys->millisec());
	if(len args != 2){
		sys->fprint(sys->fildes(2), "usage: xenith_hostile dir\n");
		raise "fail:usage";
	}
	dir := hd tl args;
	sys->create(dir, Sys->OREAD, Sys->DMDIR|8r777);
	sys->create(dir+"/pipe", Sys->OREAD, Sys->DMDIR|8r777);
	if(sys->bind("#s", dir, Sys->MBEFORE) < 0)
		fail(sys->sprint("bind #s %s: %r", dir));
	if(sys->bind("#|", dir+"/pipe", Sys->MREPL) < 0)
		fail(sys->sprint("bind #| %s/pipe: %r", dir));
	for(i := 0; i < len files; i++){
		(name, how) := files[i];
		io := sys->file2chan(dir, name);
		if(io == nil)
			fail(sys->sprint("file2chan %s/%s: %r", dir, name));
		spawn serve(io, how);
	}
}

fail(s: string)
{
	sys->fprint(sys->fildes(2), "xenith_hostile: %s\n", s);
	raise "fail:"+s;
}

serve(io: ref Sys->FileIO, how: int)
{
	n := 0;
	for(;;) alt{
	(off, count, nil, rc) := <-io.read =>
		if(rc == nil)
			continue;	# a close
		n++;
		case how {
		Never =>
			held = rc :: held;
		Slow =>
			spawn reply(rc, array of byte sys->sprint("slow line %d\n", n), nil, rand->rand(2000));
		Late =>
			if(off == 0)
				spawn reply(rc, array of byte "a late line\nand another\n", nil, 3000);
			else
				spawn reply(rc, nil, nil, 0);
		Endless =>
			b := array[count] of byte;
			for(i := 0; i < count; i++)
				b[i] = byte ("endless text\n"[i%13]);
			spawn reply(rc, b, nil, 0);
		Eof =>
			if(off == 0)
				spawn reply(rc, array of byte "one\ntwo\nthree\n", nil, 0);
			else
				spawn reply(rc, nil, nil, 0);
		Refuse =>
			spawn reply(rc, nil, "refused", 0);
		Garbage =>
			if(off >= 4096){
				spawn reply(rc, nil, nil, 0);
				break;
			}
			if(count > 4096 - off)
				count = 4096 - off;
			b := array[count] of byte;
			for(i := 0; i < count; i++)
				b[i] = byte rand->rand(256);
			spawn reply(rc, b, nil, 0);
		}
	(nil, data, nil, wc) := <-io.write =>
		if(wc == nil)
			continue;
		case how {
		Never =>
			heldw = wc :: heldw;
		Refuse =>
			spawn wreply(wc, 0, "refused", 0);
		Slow =>
			spawn wreply(wc, len data, nil, rand->rand(2000));
		* =>
			spawn wreply(wc, len data, nil, 0);
		}
	}
}

# answered from a proc of its own: a read given up on (its reader
# killed) leaves no one to take the answer
reply(rc: Sys->Rread, b: array of byte, err: string, ms: int)
{
	if(ms > 0)
		sys->sleep(ms);
	rc <-= (b, err);
}

wreply(wc: Sys->Rwrite, n: int, err: string, ms: int)
{
	if(ms > 0)
		sys->sleep(ms);
	wc <-= (n, err);
}
