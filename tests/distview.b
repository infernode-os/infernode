implement Distview;

#
# What a program running through an update has before and after it, for
# tests/dist/live.sh.  In a name space of its own it takes an agent's
# view of the tools (nsconstruct's), binds a module elsewhere as the core
# binds its pieces, loads that module and opens a file; then it waits for
# another process, which it never speaks to, to install a release, and
# looks again.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "nsconstruct.m";

include "distmod.m";

Distview: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	nsc := load NsConstruct NsConstruct->PATH;
	if(nsc == nil || len args != 4) {
		sys->print("distview: usage, or cannot load nsconstruct: %r\n");
		raise "fail:usage";
	}
	ready := hd tl args;	# made here when this is set up
	go := hd tl tl args;	# made there when the release is in
	at := hd tl tl tl args;	# a file, to bind the module over
	nsc->init();
	sys->pctl(Sys->FORKNS, nil);
	if(sys->bind(Distmod->PATH, at, Sys->MREPL) < 0)
		sys->print("bind: %r\n");
	err := nsc->restrictdir("/dis/veltro/tools", "read.dis" :: "list.dis" :: nil, 0);
	if(err != nil)
		sys->print("restrictdir: %s\n", err);
	err = nsc->restrictdir("/lib", "distlib" :: nil, 0);
	if(err != nil)
		sys->print("restrictdir /lib: %s\n", err);

	held := load Distmod Distmod->PATH;
	fd := sys->open("/dis/distmark", Sys->OREAD);
	if(held == nil || fd == nil) {
		sys->print("distview: %r\n");
		raise "fail:no release";
	}
	sys->print("agent-before%s\n", names("/dis/veltro/tools"));
	sys->print("agentlib-before%s\n", names("/lib"));
	sys->print("module-before %d\n", held->version());

	sys->create(ready, Sys->OWRITE, 8r666);
	for(i := 0; sys->stat(go).t0 < 0; i++) {
		if(i == 6000) {	# ten minutes: a FAT card on a busy machine
			sys->print("distview: no release came\n");
			raise "fail:timeout";
		}
		sys->sleep(100);
	}

	sys->print("agent-after%s\n", names("/dis/veltro/tools"));
	sys->print("agentlib-after%s\n", names("/lib"));
	sys->print("module-held %d\n", held->version());
	sys->print("module-loaded %d\n", version(Distmod->PATH));
	sys->print("module-bound %d\n", version(at));
	b := array[64] of byte;
	n := sys->read(fd, b, len b);
	if(n > 0)
		sys->print("open-file %s", string b[0:n]);
}

version(path: string): int
{
	m := load Distmod path;
	if(m == nil) {
		sys->print("load %s: %r\n", path);
		return -1;
	}
	return m->version();
}

names(dir: string): string
{
	s := "";
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return sys->sprint(" %r");
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			s += " " + d[i].name;
	}
	return s;
}
