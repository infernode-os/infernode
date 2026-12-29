implement Wdiff;

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "arg.m";
	arg: Arg;
include "wrap.m";
	wrap : Wrap;
include "sh.m";
	sh : Sh;
include "string.m";
	str : String;
include "keyring.m";
	keyring : Keyring;


Wdiff: module{
	init:	fn(nil: ref Draw->Context, nil: list of string);
};

root := "/";
bflag : int;
listing : int;
package: int;

diff(w : ref Wrap->Wrapped, name : string)
{
	wrapped := w.root+"/"+name;
	local := root+"/"+name;
	for (l := wrapped :: local :: nil; l != nil; l = tl l) {
		(ok, nil) := sys->stat(hd l);
		if (ok < 0) {
			sys->print("cannot stat %s\n", hd l);
			return;
		}
	}
	args := wrapped :: local :: nil;
	if (bflag)
		args = "-b" :: args;
	sh->run(nil, "/dis/diff.dis" :: args);	# its status says only that they differ
}
	
# does an update after the one that installed name take it away?
removed(w : ref Wrap->Wrapped, i : int, name : string) : int
{
	for(; i < w.nu; i++){
		b := bufio->open(w.u[i].dir+"/remove", Sys->OREAD);
		while(b != nil && (s := b.gets('\n')) != nil)
			if(s == name+"\n" || s == name)
				return 1;
		if(b != nil && b.flush() == Bufio->ERROR)
			fatal(sys->sprint("error reading %s/remove: %r", w.u[i].dir));
	}
	return 0;
}

fatal(err : string)
{
	sys->fprint(sys->fildes(2), "wdiff: %s\n", err);
	if(wrap != nil)
		wrap->end();
	raise "fail:error";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	arg = load Arg Arg->PATH;
	keyring = load Keyring Keyring->PATH;
	wrap = load Wrap Wrap->PATH;
	wrap->init(bufio);
	sh = load Sh Sh->PATH;
	str = load String String->PATH;
	if(sh == nil || str == nil)
		fatal(sys->sprint("cannot load a module: %r"));

	arg->init(args);
	while ((c := arg->opt()) != 0) {
		case c {
			'b' =>
				bflag = 1;
			'l' =>
				listing = 1;
			'p' =>
				package = 1;
			'r' =>
				root = arg->arg();
				if (root == nil)
					fatal("missing root name");
			* =>
				fatal(sys->sprint("bad argument -%c", c));
		}
	}
	args = arg->argv();
	if (args == nil || tl args != nil)
		fatal("usage: install/wdiff [-blp] [-r root] package");
	w := wrap->openwraphdr(hd args, root, nil, !listing);
	if (w == nil)
		fatal("no such package found");

	if(package){
		while(w.nu > 0 && w.u[w.nu-1].typ == wrap->UPD)
			w.nu--;
	}

	digest := array[keyring->MD5dlen] of { * => byte 0 };
	digest0 := array[keyring->MD5dlen] of { * => byte 0 };

	# loop through each md5sum file of each package in increasing time order
	for(i := 0; i < w.nu; i++){
		b := bufio->open(w.u[i].dir+"/md5sum", Sys->OREAD);
		if (b == nil)
			fatal("md5sum file not found");
		while ((p := b.gets('\n')) != nil) {
			lst := str->unquoted(p);
			if (len lst != 2)
				fatal("error in md5sum file");
			p = hd lst;
			q := root+"/"+p;
			(ok, dir) := sys->stat(q);
			if (ok >= 0 && (dir.mode & Sys->DMDIR))
				continue;
			t: int;
			(ok, t) = wrap->getfileinfo(w, p, nil, digest0, nil);
			if(ok < 0){
				sys->print("cannot happen\n");
				continue;
			}
			if(t != w.u[i].time)	# covered by later update
				continue;
			if (wrap->md5file(q, digest) < 0) {
				if(!removed(w, i+1, p))
					sys->print("%s removed\n", p);
				continue;
			}
			if(wrap->memcmp(digest, digest0, Keyring->MD5dlen) == 0)
				continue;
			if (listing)
				sys->print("%s modified\n", p);
			else
				diff(w, p);
		}
	}
	wrap->end();
}
