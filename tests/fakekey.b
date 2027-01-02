implement Fakekey;

#
# fakekey mode secret dir - a security key for tests, at ctl, cred
# and derive in dir as #h serves them (docs/second-factor-auth.md), with
# dir a #s directory bound there first.  What it derives is HMAC-SHA-256
# under its secret of the credential and the salt, as a key's hmac-secret
# is, so two with one secret are one key and with another, another.
# mode: touch (each request is a touch given), PIN digits (the requests
# must bring that PIN), hang (nobody touches it, ever).  Each derive's
# answer is its opener's own.  Not a _test: keyslot_test and
# tests/host/venti_seal_test.sh run it.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "keyring.m";
	kr: Keyring;

Fakekey: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

mode, secret: string;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	kr = load Keyring Keyring->PATH;
	args = tl args;
	if(len args != 3){
		sys->fprint(sys->fildes(2), "usage: fakekey touch|hang|pin secret dir\n");
		raise "fail:usage";
	}
	mode = hd args;
	secret = hd tl args;
	dir := hd tl tl args;
	ctl := sys->file2chan(dir, "ctl");
	cred := sys->file2chan(dir, "cred");
	derive := sys->file2chan(dir, "derive");
	if(ctl == nil || cred == nil || derive == nil){
		sys->fprint(sys->fildes(2), "fakekey: file2chan: %r\n");
		raise "fail:file2chan";
	}
	spawn serve(ctl, cred, derive);
}

mac(s: string): string
{
	d := array[Keyring->SHA256dlen] of byte;
	b := array of byte s;
	kr->hmac_sha256(b, len b, array of byte secret, d, nil);
	t := "";
	for(i := 0; i < len d; i++)
		t += sys->sprint("%.2x", int d[i]);
	return t;
}

# "" or why not
pinok(l: list of string): string
{
	if(mode == "touch"){
		if(l != nil)
			return "PIN_NOT_SET";
		return "";
	}
	if(l == nil)
		return "PIN_REQUIRED";
	if(hd l != mode)
		return "PIN_INVALID";
	return "";
}

serve(ctl, cred, derive: ref Sys->FileIO)
{
	made := "";
	n := 0;
	answers: list of (int, string);
	for(;;) alt {
	(nil, nil, nil, rc) := <-ctl.read =>
		if(rc != nil)
			rc <-= (nil, "write only");
	(nil, data, nil, wc) := <-ctl.write =>
		if(wc == nil)
			break;
		(nil, f) := sys->tokenize(string data, " \n");
		if(f != nil && hd f == "clear"){
			made = "";
			wc <-= (len data, nil);
		}else if(f != nil && hd f == "enroll"){
			if(mode == "hang")
				break;
			if((e := pinok(tl f)) != ""){
				wc <-= (0, e);
				break;
			}
			made = mac("credential " + string n++)[0:32];
			wc <-= (len data, nil);
		}else
			wc <-= (0, "bad ctl");
	(off, nil, nil, rc) := <-cred.read =>
		if(rc != nil)
			rc <-= (part(made + "\n", off), nil);
	(nil, nil, nil, wc) := <-cred.write =>
		if(wc != nil)
			wc <-= (0, "read only");
	(off, nil, fid, rc) := <-derive.read =>
		if(rc == nil){
			a: list of (int, string);
			for(; answers != nil; answers = tl answers)
				if((hd answers).t0 != fid)
					a = hd answers :: a;
			answers = a;
			break;
		}
		s := "\n";
		for(l := answers; l != nil; l = tl l)
			if((hd l).t0 == fid){
				s = (hd l).t1 + "\n";
				break;
			}
		rc <-= (part(s, off), nil);
	(nil, data, fid, wc) := <-derive.write =>
		if(wc == nil || mode == "hang")
			break;
		(nf, f) := sys->tokenize(string data, " \n");
		if(nf < 2){
			wc <-= (0, "bad derive");
			break;
		}
		if((e := pinok(tl tl f)) != ""){
			wc <-= (0, e);
			break;
		}
		# its own credentials alone
		mine := 0;
		for(i := 0; i < n; i++)
			if(mac("credential " + string i)[0:32] == hd f)
				mine = 1;
		if(!mine){
			wc <-= (0, "NO_CREDENTIALS");
			break;
		}
		answers = (fid, mac(hd f + " " + hd tl f)) :: answers;
		wc <-= (len data, nil);
	}
}

part(s: string, off: int): array of byte
{
	b := array of byte s;
	if(off >= len b)
		return nil;
	return b[off:];
}
