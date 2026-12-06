implement Fakebio;

#
# fakebio mode store — a phone's biometric store for tests, at
# /phone/bio_status, /phone/bio_store and /phone/bio_retrieve as
# devphone(3) serves them (bioauth(2)), with /phone a #s directory bound
# there first.  mode: allow (each retrieve is a face accepted), deny (a
# face refused), unsupported (no biometrics).  The slots are kept in the
# file store, "name payload" a line, so they outlive the emulator as a
# phone's do; each store and retrieve is logged to store.log.  Not a
# _test: tests/host/logon_bio_test.sh runs it.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "string.m";
	str: String;

Fakebio: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

mode, storef: string;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	args = tl args;
	if(len args != 2){
		sys->fprint(sys->fildes(2), "usage: fakebio allow|deny|unsupported store\n");
		raise "fail:usage";
	}
	mode = hd args;
	storef = hd tl args;
	st := sys->file2chan("/phone", "bio_status");
	sto := sys->file2chan("/phone", "bio_store");
	ret := sys->file2chan("/phone", "bio_retrieve");
	if(st == nil || sto == nil || ret == nil){
		sys->fprint(sys->fildes(2), "fakebio: file2chan: %r\n");
		raise "fail:file2chan";
	}
	spawn serve(st, sto, ret);
}

serve(st, sto, ret: ref Sys->FileIO)
{
	slotof: list of (int, string);		# a retrieve's fid, the slot it named
	for(;;) alt {
	(off, nil, nil, rc) := <-st.read =>
		if(rc == nil)
			break;
		s := "available\n";
		if(mode == "unsupported")
			s = "unsupported\n";
		rc <-= (part(s, off), nil);
	(nil, nil, nil, wc) := <-st.write =>
		if(wc != nil)
			wc <-= (0, "read only");
	(nil, nil, nil, rc) := <-sto.read =>
		if(rc != nil)
			rc <-= (nil, "write only");
	(nil, data, nil, wc) := <-sto.write =>
		if(wc == nil)
			break;
		(name, payload) := str->splitl(string data, "\n");
		if(payload == nil){
			wc <-= (0, "bad store");
			break;
		}
		payload = payload[1:];
		save(name, payload);
		log("store " + name + " " + payload);
		wc <-= (len data, nil);
	(nil, data, fid, wc) := <-ret.write =>
		if(wc == nil)
			break;
		name := string data;
		if(len name > 0 && name[len name - 1] == '\n')
			name = name[0:len name - 1];
		slotof = (fid, name) :: slotof;
		wc <-= (len data, nil);
	(off, nil, fid, rc) := <-ret.read =>
		if(rc == nil)
			break;
		name: string;
		for(l := slotof; l != nil; l = tl l)
			if((hd l).t0 == fid)
				name = (hd l).t1;
		if(off > 0){
			rc <-= (nil, nil);
			break;
		}
		if(mode != "allow"){
			log("retrieve " + name + " refused");
			rc <-= (nil, "biometric: refused");
			break;
		}
		p := loadslot(name);
		if(p == nil){
			log("retrieve " + name + " none");
			rc <-= (nil, "biometric: no such slot");
			break;
		}
		log("retrieve " + name + " ok");
		rc <-= (array of byte p, nil);
	}
}

part(s: string, off: int): array of byte
{
	b := array of byte s;
	if(off >= len b)
		return nil;
	return b[off:];
}

slots(): list of (string, string)
{
	fd := sys->open(storef, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	l: list of (string, string);
	for((nil, lines) := sys->tokenize(string buf[0:n], "\n"); lines != nil; lines = tl lines){
		(name, p) := str->splitl(hd lines, " ");
		if(p != nil)
			l = (name, p[1:]) :: l;
	}
	return l;
}

loadslot(name: string): string
{
	for(l := slots(); l != nil; l = tl l)
		if((hd l).t0 == name)
			return (hd l).t1;
	return nil;
}

save(name, payload: string)
{
	s := "";
	for(l := slots(); l != nil; l = tl l)
		if((hd l).t0 != name)
			s += (hd l).t0 + " " + (hd l).t1 + "\n";
	s += name + " " + payload + "\n";
	fd := sys->create(storef, Sys->OWRITE, 8r600);
	if(fd != nil)
		sys->fprint(fd, "%s", s);
}

log(s: string)
{
	f := storef + ".log";
	fd := sys->open(f, Sys->OWRITE);
	if(fd == nil)
		fd = sys->create(f, Sys->OWRITE, 8r600);
	if(fd == nil)
		return;
	sys->seek(fd, big 0, Sys->SEEKEND);
	sys->fprint(fd, "%s\n", s);
}
