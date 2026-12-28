implement Convpasswd;

include "sys.m";
	sys: Sys;
include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "keyring.m";
	keyring: Keyring;
	IPint: import keyring;

include "security.m";

include "arg.m";

Convpasswd: module
{
	init:	fn(nil: ref Draw->Context, nil: list of string);
};

PW: adt {
	id:	string;			# user id
	pw:	array of byte;	# password hashed by SHA
	expire:	int;		# expiration time (epoch seconds)
	other:	string;		# about the account	
};

mntpt := "/mnt/keys";

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	keyring = load Keyring Keyring->PATH;
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		noload(Arg->PATH);
	arg := load Arg Arg->PATH;
	if(arg == nil)
		noload(Arg->PATH);
	force := 0;
	verbose := 0;
	arg->init(args);
	arg->setusage("convpasswd [-f] [-v] [-m /mnt/keys] [passwordfile]");
	while((o := arg->opt()) != 0)
		case o {
		'f' =>		force = 1;
		'm' =>	mntpt = arg->earg();
		'v' =>	verbose = 1;
		* =>		arg->usage();
		}
	args = arg->argv();
	arg = nil;

	f := "/keydb/password";
	if(args != nil)
		f = hd args;
	iob := bufio->open(f, Bufio->OREAD);
	if(iob == nil)
		error(sys->sprint("%s: %r", f));
	bad := made := 0;
	for(line := 1; (s := iob.gets('\n')) != nil; line++) {
		(n, tokl) := sys->tokenize(s, ":\n");
		hash: ref IPint;
		if(n >= 3)
			hash = IPint.b64toip(hd tl tokl);
		# a time that was no number was 0, which is never
		if (n < 3 || hash == nil || !isnum(hd tl tl tokl)){
			sys->fprint(sys->fildes(2), "convpasswd: %s:%d: invalid format\n", f, line);
			bad = 1;
			continue;
		}
		pw := ref PW;
		pw.id = hd tokl;
		pw.pw = hash.iptobytes();
		pw.expire = int hd tl tl tokl;
		if (n==3)
			pw.other = nil;
		else
			pw.other = hd tl tl tl tokl;
		(wrote, err) := writekey(pw, force);
		if(err != nil)
			error(sys->sprint("error writing /mnt/keys entry for %s: %s", pw.id, err));
		made += wrote;
		if(verbose)
			sys->print("%s\n", pw.id);
	}
	if(iob.flush() == Bufio->ERROR)
		error(sys->sprint("error reading %s, the rest of it not converted: %r", f));
	if(made)
		sys->fprint(sys->fildes(2), "convpasswd: no login takes a password in this file's form (SHA-1): set each user's with auth/changelogin\n");
	if(bad)
		raise "fail:errors";
}

isnum(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return len s > 0;
}

noload(p: string)
{
	error(sys->sprint("can't load %s: %r", p));
}

error(s: string)
{
	sys->fprint(sys->fildes(2), "convpasswd: %s\n", s);
	raise "fail:error";
}

writekey(pw: ref PW, force: int): (int, string)
{
	dir := mntpt+"/"+pw.id;
	if(sys->open(dir, Sys->OREAD) == nil){
		# make it
		d := sys->create(dir, Sys->OREAD, Sys->DMDIR|8r600);
		if(d == nil)
			return (0, sys->sprint("can't create %s: %r", dir));
	}else if(!force)
		return (0, nil);		# leave existing entry alone
	secret := dir+"/secret";
	fd := sys->open(secret, Sys->OWRITE);
	if(fd == nil)
		return (0, sys->sprint("can't open %s: %r", secret));
	if(sys->write(fd, pw.pw, len pw.pw) != len pw.pw)
		return (0, sys->sprint("error writing %s: %r", secret));
	expire := dir+"/expire";
	fd = sys->open(expire, Sys->OWRITE);
	if(fd == nil)
		return (0, sys->sprint("can't open %s: %r", expire));
	if(sys->fprint(fd, "%d", pw.expire) < 0)
		return (0, sys->sprint("error writing %s: %r", expire));
	# no equivalent of `other'
	return (1, nil);
}
