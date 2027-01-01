implement Dissign;

#
# dissign: Dis modules signed (dis(6)) by the key factotum has, for sign(3).
#
#	auth/dissign file ...	# sign each, in its place
#	auth/dissign -s file ...	# take the signature off
#	auth/dissign -n file ...	# name those that have none
#
# The key is the one an auditfs(4) log is signed with (proto=sign
# service=audit); it stays in factotum.  What it signs is the text
# "dis sha384 <hash>", which is no record of a log.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
include "dis.m";
	dis: Dis;
include "keyring.m";
	kr: Keyring;
include "encoding.m";
	base64: Encoding;
include "factotum.m";
	fac: Factotum;

Dissign: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Algsha384mldsa87: con 3;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	arg := load Arg Arg->PATH;
	dis = load Dis Dis->PATH;
	kr = load Keyring Keyring->PATH;
	base64 = load Encoding Encoding->BASE64PATH;
	fac = load Factotum Factotum->PATH;
	if(arg == nil || dis == nil || kr == nil || base64 == nil || fac == nil)
		fail(sys->sprint("cannot load a module: %r"));
	fac->init();
	strip := names := 0;
	arg->init(args);
	arg->setusage("auth/dissign [-sn] file ...");
	while((c := arg->opt()) != 0)
		case c {
		's' =>	strip = 1;
		'n' =>	names = 1;
		* =>	arg->usage();
		}
	args = arg->argv();
	if(args == nil)
		arg->usage();
	for(; args != nil; args = tl args){
		f := hd args;
		if(names){
			m := array[4] of byte;
			fd := sys->open(f, Sys->OREAD);
			if(fd == nil || sys->readn(fd, m, 4) != 4)
				fail(sys->sprint("%s: cannot be read: %r", f));
			if(get4(m) != Dis->SMAGIC)
				sys->print("%s\n", f);
			continue;
		}
		(b, mode, err) := body(f);
		h: array of byte;
		if(err == nil && !strip)
			(h, err) = signature(b);
		if(err == nil)
			err = put(f, mode, h, b);
		if(err != nil)
			fail(f + ": " + err);
	}
}

fail(s: string)
{
	sys->fprint(sys->fildes(2), "dissign: %s\n", s);
	raise "fail:error";
}

# what of the file is signed: all after the magic number, and the signature it has
body(f: string): (array of byte, int, string)
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return (nil, 0, sys->sprint("%r"));
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return (nil, 0, sys->sprint("%r"));
	b := array[int d.length] of byte;
	if(len b < 8 || sys->readn(fd, b, len b) != len b)
		return (nil, 0, "cannot be read");
	case get4(b) {
	Dis->XMAGIC =>
		return (b[4:], d.mode, nil);
	Dis->SMAGIC =>
		n := get4(b[4:]);
		if(n > 0 && n <= len b - 8)
			return (b[8+n:], d.mode, nil);
	}
	return (nil, 0, "not a Dis module");
}

# an operand of four bytes (dis(6)); -1 if it is another
get4(b: array of byte): int
{
	if((int b[0] & 16rC0) != 16rC0)
		return -1;
	return (int b[0] & 16r3F)<<24 | int b[1]<<16 | int b[2]<<8 | int b[3];
}

put4(v: int): array of byte
{
	return array[] of {byte (16rC0 | v>>24), byte (v>>16), byte (v>>8), byte v};
}

signature(b: array of byte): (array of byte, string)
{
	digest := array[Keyring->SHA384dlen] of byte;
	kr->sha384(b, len b, digest, nil);
	text := "dis sha384 ";
	for(i := 0; i < len digest; i++)
		text += sys->sprint("%.2x", int digest[i]);

	fd := fac->open();
	if(fd == nil)
		return (nil, "no factotum");
	(o, a) := fac->rpc(fd, "start", array of byte "proto=sign service=audit role=client");
	if(o == "ok")
		(o, a) = fac->rpc(fd, "write", array of byte text);
	if(o != "ok")
		return (nil, "factotum: " + string a);
	cert := "";
	for(;;){
		(o, a) = fac->rpc(fd, "read", nil);
		if(o == "done")
			break;
		if(o != "ok")
			return (nil, "factotum: " + string a);
		cert += string a;
	}
	# alg, hash, signer, expires, signature (keyring-certtostr(2))
	(n, l) := sys->tokenize(cert, "\n");
	if(n != 5 || hd l != "mldsa87" || hd tl l != "sha384")
		return (nil, "not an ML-DSA-87 signature");
	l = tl tl l;
	signer := array of byte hd l;
	exp := int hd tl l;
	sig := base64->dec(hd tl tl l);
	if(len signer > 100 || len sig == 0)
		return (nil, "not a signature that fits");
	h := array[12 + len signer + len sig] of {* => byte 0};
	h[0] = byte Algsha384mldsa87;
	h[5] = byte (exp>>24);
	h[6] = byte (exp>>16);
	h[7] = byte (exp>>8);
	h[8] = byte exp;
	h[11] = byte len signer;
	h[12:] = signer;
	h[12+len signer:] = sig;
	return (h, nil);
}

# written beside it and moved into its place: never half of one
put(f: string, mode: int, h, b: array of byte): string
{
	t := f + ".new";
	fd := sys->create(t, Sys->OWRITE, mode & 8r777);
	if(fd == nil)
		return sys->sprint("%r");
	m := put4(Dis->XMAGIC);
	if(h != nil){
		m = array[8 + len h] of byte;
		m[0:] = put4(Dis->SMAGIC);
		m[4:] = put4(len h);
		m[8:] = h;
	}
	if(sys->write(fd, m, len m) != len m || sys->write(fd, b, len b) != len b)
		return sys->sprint("%r");
	fd = nil;
	d := sys->nulldir;
	for(i := len f; i > 0 && f[i-1] != '/'; i--)
		;
	d.name = f[i:];
	if(sys->remove(f) < 0 || sys->wstat(t, d) < 0)
		return sys->sprint("%r");
	return nil;
}
