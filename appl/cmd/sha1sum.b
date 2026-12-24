implement SHA1sum;

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "keyring.m";
	kr: Keyring;

SHA1sum: module
{
	init: fn(nil : ref Draw->Context, argv: list of string);
};

stderr: ref Sys->FD;
bits := 160;	# SHA-1; -2 bits: SHA-2, as in Plan 9

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	kr = load Keyring Keyring->PATH;
	arg := load Arg Arg->PATH;
	if(arg == nil){
		sys->fprint(stderr, "sha1sum: cannot load %s: %r\n", Arg->PATH);
		raise "fail:load";
	}
	arg->init(argv);
	arg->setusage("sha1sum [-2 bits] [file ...]");
	while((c := arg->opt()) != 0)
		case c {
		'2' =>
			case s := arg->earg() {
			"224" or "256" or "384" or "512" =>
				bits = int s;
			* =>
				sys->fprint(stderr, "sha1sum: unknown number of sha2 bits: %s\n", s);
				raise "fail:usage";
			}
		* =>
			arg->usage();
		}
	a := arg->argv();
	err := 0;
	if(a != nil){
		for( ; a != nil; a = tl a) {
			s := hd a;
			fd := sys->open(s, Sys->OREAD);
			if (fd == nil) {
				sys->fprint(stderr, "sha1sum: cannot open %s: %r\n", s);
				err = 1;
			} else
				err |= sha1sum(fd, s);
		}
	} else
		err |= sha1sum(sys->fildes(0), "");
	if(err)
		raise "fail:error";
}

sha(buf: array of byte, n: int, digest: array of byte, state: ref Keyring->DigestState): ref Keyring->DigestState
{
	case bits {
	224 =>	return kr->sha224(buf, n, digest, state);
	256 =>	return kr->sha256(buf, n, digest, state);
	384 =>	return kr->sha384(buf, n, digest, state);
	512 =>	return kr->sha512(buf, n, digest, state);
	}
	return kr->sha1(buf, n, digest, state);
}

sha1sum(fd: ref Sys->FD, file: string): int
{
	err := 0;
	buf := array[Sys->ATOMICIO] of byte;
	state: ref Keyring->DigestState = nil;
	nbytes := big 0;
	while((nr := sys->read(fd, buf, len buf)) > 0){
		state = sha(buf, nr, nil, state);
		nbytes += big nr;
	}
	if(nr < 0) {
		sys->fprint(stderr, "sha1sum: error reading %s: %r\n", file);
		return 1;	# a sum of some of it is not its sum
	}
	digest := array[bits/8] of byte;
	sha(buf, 0, digest, state);
	sum := "";
	for(i:=0; i<len digest; i++)
		sum += sys->sprint("%2.2ux", int digest[i]);
	if(file != nil)
		sum += "\t"+file;
	if(sys->print("%s\n", sum) < 0){
		sys->fprint(stderr, "sha1sum: write error: %r\n");
		err = 1;
	}
	return err;
}
