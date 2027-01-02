implement Samprobe;

#
# Run wm/sam's engine (appl/lib/sam/samengine.b) on cases made by
# tools/cmdfuzz/sam.py, with no window: a terminal that answers just
# enough of the protocol to have commands run.  Not a test by itself.
#
#	samprobe file cmds
#
# File is edited by the commands in cmds, each sent as typed (a ^A
# between one and the next), and the text there is then printed.
#

include "sys.m";
	sys: Sys;
	FD: import sys;
include "draw.m";

Samengine: module
{
	PATH:	con "/dis/lib/sam/samengine.dis";
	run:	fn(io: ref Sys->FD, args: list of string);
};

Samprobe: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

# message numbers of appl/lib/sam/samstub.m
Tversion: con 0;
Tstartcmdfile: con 1;
Tstartfile: con 5;
Ttype: con 7;
Hcurrent: con 2;
Hgrow: con 5;
Hunlock: con 8;
Horigin: con 10;
Hgrowdata: con 13;
Hexit: con 24;
CMDTAG: con 1000;

opened := 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	file := hd tl args;
	cmdf := hd tl tl args;
	outf := cmdf + ".out";
	engine := load Samengine Samengine->PATH;
	fds := array[2] of ref FD;
	sys->pipe(fds);
	pidc := chan of int;
	spawn runengine(engine, fds[1], file :: nil, pidc);
	pid := <-pidc;
	fds[1] = nil;
	io := fds[0];
	msgs := chan of (int, array of byte);
	spawn reader(io, msgs, pidc);
	rpid := <-pidc;
	send(io, Tversion, array[2] of {* => byte 0});
	b := array[8] of {* => byte 0};
	b[0] = byte CMDTAG;
	b[1] = byte (CMDTAG>>8);
	send(io, Tstartcmdfile, b);
	ok := (cmdlen := settle(io, msgs, 0)) >= 0;
	cmds := readfile(cmdf) + "\u0001w " + outf + "\n";
	(nil, l) := sys->tokenize(cmds, "\u0001");
	for(; ok && l != nil; l = tl l){
		s := hd l;
		d := array of byte s;
		b = array[6+len d] of byte;
		b[0] = byte CMDTAG;
		b[1] = byte (CMDTAG>>8);
		for(k := 0; k < 4; k++)
			b[2+k] = byte (cmdlen >> 8*k);
		b[6:] = d;
		send(io, Ttype, b);
		cmdlen = settle(io, msgs, cmdlen + len s);
		ok = cmdlen >= 0;
	}
	kill(pid);
	kill(rpid);
	if(!ok){
		sys->fprint(sys->fildes(2), "samprobe: no answer\n");
		raise "fail:no answer";
	}
	sys->print("%s", readfile(outf));
	sys->remove(outf);
}

runengine(e: Samengine, fd: ref FD, args: list of string, c: chan of int)
{
	c <-= sys->pctl(0, nil);
	e->run(fd, args);
}

# take what the engine says until it unlocks the terminal and says no
# more of files to open; the command window's length, or -1
settle(io: ref FD, msgs: chan of (int, array of byte), cmdlen: int): int
{
	tick := chan of int;
	spawn timer(tick, 60000);
	pid := <-tick;
	locks := 1;
	while(locks > 0) alt {
	(typ, d) := <-msgs =>
		case typ {
		-1 or Hexit =>
			locks = 0;
			cmdlen = -1;
		Hunlock or Horigin =>
			locks--;
		Hcurrent =>
			# the first the file is made current, open its window
			if(opened || (int d[0] | int d[1]<<8) == CMDTAG)
				continue;
			opened = 1;
			b := array[8] of {* => byte 0};
			b[0:] = d[0:2];
			send(io, Tstartfile, b);
			locks++;
		Hgrow or Hgrowdata =>
			if((int d[0] | int d[1]<<8) == CMDTAG){
				if(typ == Hgrowdata)
					sys->fprint(sys->fildes(2), "%s", string d[10:]);
				cmdlen += int d[6] | int d[7]<<8 | int d[8]<<16 | int d[9]<<24;
			}
		}
	<-tick =>
		return -1;
	}
	kill(pid);
	return cmdlen;
}

reader(fd: ref FD, c: chan of (int, array of byte), pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	hdr := array[3] of byte;
	while(sys->readn(fd, hdr, 3) == 3){
		d := array[int hdr[1] | int hdr[2]<<8] of byte;
		if(sys->readn(fd, d, len d) != len d)
			break;
		c <-= (int hdr[0], d);
	}
	c <-= (-1, nil);
}

send(io: ref FD, typ: int, d: array of byte)
{
	b := array[3+len d] of byte;
	b[0] = byte typ;
	b[1] = byte len d;
	b[2] = byte (len d>>8);
	b[3:] = d;
	sys->write(io, b, len b);
}

timer(c: chan of int, ms: int)
{
	c <-= sys->pctl(0, nil);
	sys->sleep(ms);
	c <-= 1;
}

kill(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return "";
	b := array[8192] of byte;
	n := 0;
	while((r := sys->read(fd, b[n:], len b - n)) > 0)
		if((n += r) == len b){
			nb := array[2*n] of byte;
			nb[0:] = b;
			b = nb;
		}
	return string b[0:n];
}
