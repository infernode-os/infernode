implement Devkey;

# devkey name file: a new public key of that name, for settings_strict_test.sh

include "sys.m";
	sys: Sys;
include "draw.m";
include "keyring.m";

Devkey: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	kr := load Keyring Keyring->PATH;
	args = tl args;
	b := array of byte kr->pktostr(kr->sktopk(kr->genSK("mldsa87", hd args, 0)));
	fd := sys->create(hd tl args, Sys->OWRITE, 8r644);
	if(fd == nil || sys->write(fd, b, len b) != len b)
		raise "fail:write";
}
