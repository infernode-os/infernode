implement Legacyrun;

#
# legacyrun cmd [arg ...]: the command run with the legacy cryptographic
# pieces bound after the core's, as an exception to the core has them
# (legacy(2)).  For tests alone: a bare emulator is in the core, and a
# test whose command line must speak to a peer that has not moved (an
# OpenSSL server on X25519, a P-256 key), or must be such a peer, runs
# it through this.  A program a session runs is an exception by its own
# call of Legacy->bind, listed in /lib/sh/core, never by this.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "sh.m";

include "legacy.m";

Legacyrun: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	if(len argv < 2) {
		sys->fprint(sys->fildes(2), "usage: legacyrun cmd [arg ...]\n");
		raise "fail:usage";
	}
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil) {
		sys->fprint(sys->fildes(2), "legacyrun: cannot load %s: %r\n", Legacy->PATH);
		raise "fail:load";
	}
	if((e := legacy->bind()) != nil) {
		sys->fprint(sys->fildes(2), "legacyrun: %s\n", e);
		raise "fail:bind";
	}
	sh := load Sh Sh->PATH;
	if(sh == nil) {
		sys->fprint(sys->fildes(2), "legacyrun: cannot load %s: %r\n", Sh->PATH);
		raise "fail:load";
	}
	if((e = sh->run(ctxt, tl argv)) != nil)
		raise "fail:" + e;
}
