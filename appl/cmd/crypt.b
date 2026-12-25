implement Crypt;

# encrypt/decrypt from stdin to stdout

include "sys.m";
	sys: Sys;
	stderr: ref Sys->FD;
include "draw.m";
include "keyring.m";
	keyring: Keyring;
include "string.m";
	str: String;
include "security.m";
	ssl: SSL;
include "bufio.m";
include "msgio.m";
	msgio: Msgio;
include "arg.m";

Crypt: module {
	init: fn(nil: ref Draw->Context, argv: list of string);
};

Ehungup: con "i/o on hungup channel";

ALGSTR: con "alg ";
DEFAULTALG: con "aes_256_gcm";
KDFSTR: con "pbkdf2_sha384 ";
Iterations: con 200000;	# PBKDF2's, for a new file
Maxiterations: con 10000000;	# and the most a file may ask for
Saltlen: con 32;

# A file whose key derivation says "end" has this and the data's length
# (eight bytes, the first the highest) after the data, encrypted as part
# of it.  The records are each authenticated but nothing says which is
# the last, so a file cut short was whatever came before the cut.  The
# word goes into the key's derivation too: taken out of the header, the
# key is another.
#
# A file whose derivation says "end alg" has the algorithm's name in the
# key's derivation as well.  The header is in clear and names the
# algorithm; ssl(3) takes "clear", which needs no key, so a file whose
# header said so was decrypted under any key, end mark and all (the mark
# is no secret).  Only an algorithm that authenticates is taken, to
# encrypt or to decrypt, and a header changed to name another is another
# key.  A file with "end" alone is one made before that: still read,
# under the same two algorithms.
Endmark: con "crypt end";
Endlen: con 9 + 8;

usage()
{
	sys->fprint(stderr, "usage: crypt [-?] [-d] [-k secret] [-f secretfile] [-a alg]\n");
	sys->fprint(stderr, "algorithms:");
	for (i := 0; i < len algs; i++)
		sys->fprint(stderr, " %s", algs[i]);
	sys->fprint(stderr, "\n");
	fail("bad usage");
}

badmodule(m: string)
{
	sys->fprint(stderr, "crypt: cannot load %s: %r\n", m);
	fail("bad module");
}

headers: con 1;

# what ssl(3) has that authenticates what it carries
algs := array[] of {"aes_256_gcm", "hmac_sha384"};

checkalg(alg: string)
{
	for (i := 0; i < len algs; i++)
		if (algs[i] == alg)
			return;
	if (len alg > 32)	# a header's, in clear: anyone's
		alg = alg[0:32] + "...";
	what := "";
	for (i = 0; i < len algs; i++)
		what += " " + algs[i];
	error(sys->sprint("%q is not an algorithm that authenticates what it carries: those are%s", alg, what));
}
verbose := 0;

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	str = load String String->PATH;
	if (str == nil)
		badmodule(String->PATH);
	ssl = load SSL SSL->PATH;
	if (ssl == nil)
		badmodule(SSL->PATH);
	keyring = load Keyring Keyring->PATH;
	if (keyring == nil)
		badmodule(Keyring->PATH);
	msgio = load Msgio Msgio->PATH;
	if (msgio == nil)
		badmodule(Msgio->PATH);
	msgio->init();

	arg := load Arg Arg->PATH;
	if (arg == nil)
		badmodule(Arg->PATH);

	decrypt := 0;
	secret: array of byte;
	fromfile := 0;
	ended := 1;
	bound := 1;
	alg := DEFAULTALG;

	arg->init(argv);
	while ((opt := arg->opt()) != 0) {
		case opt {
		'd' =>
			decrypt = 1;
		'k' =>
			if ((s := arg->arg()) == nil)
				usage();
			secret = array of byte s;
		'f' =>
			if ((f := arg->arg()) == nil)
				usage();
			secret = readfile(f);
			fromfile = 1;
			if (secret == nil)
				error("no key in " + f);
		'a' =>
			if ((alg = arg->arg()) == nil)
				usage();
		'?' =>
			for (i := 0; i < len algs; i++)
				sys->print("%s\n", algs[i]);
			return;
		'v' =>
			verbose = 1;
		* =>
			usage();
		}
	}
	argv = arg->argv();
	if (argv != nil)
		usage();
	if (!decrypt)
		checkalg(alg);
	if(secret == nil)
		secret = array of byte readpassword();
	if(len secret == 0)
		error("no key given");
	salt: array of byte;
	iter := Iterations;
	if (headers) {
		# deal with header - the header encodes the algorithm along with the data,
		# then the key's derivation: its salt, new for each file, and iterations
		if (decrypt) {
			msg := msgio->getmsg(sys->fildes(0));
			if (msg != nil)
				alg = string msg;
			if (msg == nil || len alg < len ALGSTR || alg[0:len ALGSTR] != ALGSTR)
				error("couldn't get decrypt algorithm");
			alg = alg[len ALGSTR:];
			checkalg(alg);
			msg = msgio->getmsg(sys->fildes(0));
			kdf := string msg;
			if (msg == nil || len kdf < len KDFSTR || kdf[0:len KDFSTR] != KDFSTR)
				error("no key derivation in the header: not made by this crypt");
			(n, f) := sys->tokenize(kdf[len KDFSTR:], " ");
			ended = bound = 0;
			if (n == 4 && hd tl tl f == "end" && hd tl tl tl f == "alg")
				ended = bound = 1;
			else if (n == 3 && hd tl tl f == "end")
				ended = 1;
			else if (n != 2)
				error("bad key derivation in the header");
			(iter, nil) = str->toint(hd f, 10);
			if (iter < 1000 || iter > Maxiterations || len hd f > 8 || (salt = unhex(hd tl f)) == nil || len salt < 16)
				error("bad key derivation in the header");
		} else {
			salt = randombuf(Saltlen);
			msg := array of byte ("alg " + alg);
			e := msgio->sendmsg(sys->fildes(1),  msg, len msg);
			if (e == -1)
				error("couldn't write algorithm string");
			msg = array of byte sys->sprint("%s%d %s end alg", KDFSTR, iter, hex(salt));
			if (msgio->sendmsg(sys->fildes(1), msg, len msg) == -1)
				error("couldn't write the key's derivation");
		}
	}
	if (ended) {
		if (fromfile)
			while (len secret > 1 && secret[len secret-1] == byte '\n')
				secret = secret[0:len secret-1];
		more := array of byte "end";
		if (bound)
			more = array of byte ("end alg " + alg);
		nsalt := array[len salt + len more] of byte;
		nsalt[0:] = salt;
		nsalt[len salt:] = more;
		salt = nsalt;
	}
	sk := pbkdf2(secret, salt, iter);
	if (verbose)
		sys->fprint(stderr, "%scrypting with alg %s\n", (array[] of {"en", "de"})[decrypt!=0], alg);
	(err, fds, nil, nil) := cryptpipe(decrypt, alg, sk);
	if (err != nil)
		error(err);
	fed := chan[1] of string;
	spawn feed(sys->fildes(0), fds[1], ended && !decrypt, fed);
	fds[1] = nil;
	if (decrypt) {
		e := drain(fds[0], sys->fildes(1), ended);
		if (e == nil)
			e = <-fed;
		if (e != nil)
			error(e);
		if (!ended)
			sys->fprint(stderr, "crypt: warning: made by an older crypt: were it cut short, there would be no telling\n");
	} else {
		e := copyout(fds[0], sys->fildes(1));
		if (e == nil)
			e = <-fed;
		if (e != nil)
			error(e);
	}
}

# the input into the conversation, and with it the end mark
feed(src, dst: ref Sys->FD, mark: int, fed: chan of string)
{
	{
		fed <-= feed1(src, dst, mark);
	} exception e {
	"write on closed pipe" =>	# the other side has given up, and says why
		fed <-= e;
	}
}

feed1(src, dst: ref Sys->FD, mark: int): string
{
	buf := array[Sys->ATOMICIO] of byte;
	total := big 0;
	while ((n := sys->read(src, buf, len buf)) > 0) {
		if (sys->write(dst, buf, n) != n)
			return sys->sprint("encryption failed: %r");
		total += big n;
	}
	if (n < 0)
		return sys->sprint("cannot read the input: %r");
	if (mark && sys->write(dst, endmark(total), Endlen) != Endlen)
		return sys->sprint("encryption failed: %r");
	return nil;
}

endmark(total: big): array of byte
{
	m := array[Endlen] of byte;
	m[0:] = array of byte Endmark;
	for (i := Endlen - 1; i >= len Endmark; i--) {
		m[i] = byte total;
		total >>= 8;
	}
	return m;
}

copyout(src, dst: ref Sys->FD): string
{
	buf := array[Sys->ATOMICIO] of byte;
	while ((n := sys->read(src, buf, len buf)) > 0)
		if (sys->write(dst, buf, n) != n)
			return sys->sprint("cannot write the output: %r");
	if (n < 0 && (err := sys->sprint("%r")) != Ehungup)
		return "encryption failed: " + err;
	return nil;
}

# what was decrypted to the output, the end mark kept back and looked at
drain(src, dst: ref Sys->FD, mark: int): string
{
	keep := 0;
	if (mark)
		keep = Endlen;
	buf := array[Sys->ATOMICIO + keep] of byte;
	have := 0;
	total := big 0;
	while ((n := sys->read(src, buf[have:], len buf - have)) > 0) {
		have += n;
		if (have > keep) {
			o := have - keep;
			if (sys->write(dst, buf, o) != o)
				return sys->sprint("cannot write the output: %r");
			total += big o;
			buf[0:] = buf[o:have];
			have = keep;
		}
	}
	if (n < 0 && (err := sys->sprint("%r")) != Ehungup)
		return "decryption failed: " + err;
	if (mark) {
		if (have == keep) {
			m := endmark(total);
			for (i := 0; i < keep && m[i] == buf[i]; i++)
				;
			if (i == keep)
				return nil;
		}
		return "the file is cut short: what was written is only its beginning";
	}
	return nil;
}

# set up an encrypt/decrypt session; if decrypt is non-zero, then
# decrypt, else encrypt. alg is the algorithm to use; sk is the
# used as the secret key. 
# returns tuple (err, fds, cfd, dir)
# where err is non-nil on failure;
# otherwise fds is an array of two fds; writing to fds[1] will make
# crypted/decrypted data available to be read on fds[0].
# dir is the ssl directory in question.
cryptpipe(decrypt: int, alg: string, sk: array of byte): (string, array of ref Sys->FD, ref Sys->FD, string)
{
	pfd := array[2] of ref Sys->FD;
	if (sys->pipe(pfd) == -1)
		return ("pipe failed", nil, nil, nil);

	(err, c) := ssl->connect(pfd[1]);
	if (err != nil)
		return ("could not connect ssl: "+err, nil, nil, nil);
	pfd[1] = nil;
	# the stream goes one way, under sk; ssl(3) takes another secret the other
	other := array[Keyring->SHA384dlen] of byte;
	l := array of byte "crypt: the way not used";
	keyring->hmac_sha384(l, len l, sk, other, nil);
	if (decrypt)
		err = ssl->secret(c, sk, other);
	else
		err = ssl->secret(c, other, sk);
	if (err != nil) 
		return ("could not write secret: "+err, nil, nil, nil);

	if (alg != nil)
		if (sys->fprint(c.cfd, "alg %s", alg) == -1)
			return (sys->sprint("bad algorithm %s: %r", alg), nil, nil, nil);

	fds := array[2] of ref Sys->FD;
	if (decrypt) {
		fds[1] = pfd[0];
		fds[0] = c.dfd;
	} else {
		fds[1] = c.dfd;
		fds[0] = pfd[0];
	}
	return (nil, fds, c.cfd, c.dir);
}

#
# PBKDF2 (RFC 8018, SP 800-132) with HMAC-SHA-384: its first block,
# 48 bytes, all that ssl(3) takes from a secret
#
pbkdf2(pw, salt: array of byte, iter: int): array of byte
{
	u := array[len salt + 4] of byte;
	u[0:] = salt;
	u[len salt:] = array[] of {byte 0, byte 0, byte 0, byte 1};
	t := array[Keyring->SHA384dlen] of byte;
	keyring->hmac_sha384(u, len u, pw, t, nil);
	u = array[Keyring->SHA384dlen] of byte;
	u[0:] = t;
	v := array[Keyring->SHA384dlen] of byte;
	for (i := 1; i < iter; i++) {
		keyring->hmac_sha384(u, len u, pw, v, nil);
		for (j := 0; j < len t; j++)
			t[j] ^= v[j];
		(u, v) = (v, u);
	}
	return t;
}

randombuf(n: int): array of byte
{
	b := array[n] of byte;
	# the system's generator (cons(3)); /dev/random is slow clock noise
	fd := sys->open("/dev/notquiterandom", Sys->OREAD);
	if (fd == nil || sys->readn(fd, b, n) != n)
		error(sys->sprint("cannot read /dev/notquiterandom: %r"));
	return b;
}

hex(b: array of byte): string
{
	s := "";
	for (i := 0; i < len b; i++)
		s += sys->sprint("%.2ux", int b[i]);
	return s;
}

unhex(s: string): array of byte
{
	if (len s % 2)
		return nil;
	b := array[len s / 2] of byte;
	for (i := 0; i < len b; i++) {
		v := 0;
		for (k := 0; k < 2; k++) {
			c := s[2*i+k];
			case c {
			'0' to '9' => v = v*16 + c - '0';
			'a' to 'f' => v = v*16 + c - 'a' + 10;
			'A' to 'F' => v = v*16 + c - 'A' + 10;
			* => return nil;
			}
		}
		b[i] = byte v;
	}
	return b;
}

readpassword(): string
{
	bufio := load Bufio Bufio->PATH;
	Iobuf: import bufio;
	stdin := bufio->open("/dev/cons", Sys->OREAD);
	if (stdin == nil)
		error(sys->sprint("cannot open /dev/cons for the password: %r"));

	cfd := sys->open("/dev/consctl", Sys->OWRITE);
	if (cfd == nil || sys->fprint(cfd, "rawon") <= 0)
		sys->fprint(stderr, "crypt: warning: cannot hide typed password\n");
	sys->fprint(stderr, "password: ");
	s := "";
	while ((c := stdin.getc()) >= 0 && c != '\n'){
		case c {
		'\b' =>
			if (len s > 0)
				s = s[0:len s - 1];
		8r25 =>		# ^U
			s = nil;
		* =>
			s[len s] = c;
		}
	}
	sys->fprint(stderr, "\n");
	return s;
}

readfile(f: string): array of byte
{
	fd := sys->open(f, Sys->OREAD);
	if (fd == nil)
		error(sys->sprint("cannot read %s: %r", f));
	buf := array[8192] of byte;	# >8K key? get real!
	n := sys->read(fd, buf, len buf);
	if (n <= 0)
		return nil;
	return buf[0:n];
}

error(s: string)
{
	sys->fprint(stderr, "crypt: %s\n", s);
	fail("error");
}

fail(e: string)
{
	raise "fail: "+e;
}
