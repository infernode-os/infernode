implement Rootunion;

#
# rootunion(2): the one copy of what osinit's rootunion was, for the
# emulator's boot as well as the native kernel's.  Sys alone: the
# kernel loads this from its built-in root before a card is read.
#

include "sys.m";
	sys: Sys;

include "rootunion.m";

#
# Union src over dst -- and then union each shared SUBDIRECTORY too.
#
# A union binds one level: after "bind -a card/dis /dis", the name
# /dis/lib still resolves to the FIRST lib in the union, the kernel
# root's, and the card's dis/lib behind it might as well not exist.
# Every directory both trees carry (lib, sh, wm...) needs its own
# union or the kernel's copy silently hides the card's -- which
# presented as /dis/lib/auth "not existing" on a card that plainly
# held it. Directories only the card has need nothing: the top-level
# union already reaches them.
#
union(src, dst: string): (int, string)
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	(ok, nil) := sys->stat(src);
	if(ok < 0)
		return (0, nil);

	# Which subdirectories BOTH trees carry -- decided BEFORE the
	# bind, because afterwards the union itself answers every stat
	# and a card-only directory would get pointlessly unioned with
	# itself, listing its entries twice.
	shared := subdirs(src, dst);

	if(sys->bind(src, dst, Sys->MAFTER) < 0)
		return (0, sys->sprint("bind %s %s: %r", src, dst));
	err: string;
	for(; shared != nil; shared = tl shared){
		(nil, e) := union(src + "/" + hd shared, dst + "/" + hd shared);
		if(err == nil)
			err = e;
	}
	return (1, err);
}

# The directories in src; with dst, those of them dst has too.
subdirs(src, dst: string): list of string
{
	l: list of string;
	fd := sys->open(src, Sys->OREAD);
	if(fd == nil)
		return nil;
	for(;;){
		(n, dirs) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++){
			d := dirs[i];
			if((d.mode & Sys->DMDIR) == 0)
				continue;
			if(dst != nil && sys->stat(dst + "/" + d.name).t0 < 0)
				continue;
			l = d.name :: l;
		}
	}
	return l;
}

#
# An image's bridges: every tree base/bridge/NAME/dis there is, over
# dis.  Which bridges a machine has is which it carries; there is no
# list of them here or anywhere, and no bridge is nothing to do.
#
bridges(base, dis: string): list of (string, string)
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	names := sort(subdirs(base + "/bridge", nil));
	r, l: list of (string, string);
	for(; names != nil; names = tl names){
		src := base + "/bridge/" + hd names + "/dis";
		(ok, err) := union(src, dis);
		if(ok || err != nil)
			r = (src, err) :: r;
	}
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

sort(l: list of string): list of string
{
	a := array[len l] of string;
	for(i := 0; l != nil; l = tl l)
		a[i++] = hd l;
	for(i = 1; i < len a; i++){
		v := a[i];
		for(j := i; j > 0 && a[j-1] > v; j--)
			a[j] = a[j-1];
		a[j] = v;
	}
	for(i = len a - 1; i >= 0; i--)
		l = a[i] :: l;
	return l;
}
