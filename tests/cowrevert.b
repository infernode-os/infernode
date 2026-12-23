implement Cowrevert;

#
# cowrevert overlay -- discard what is staged in a cowfs overlay, for
# tests/host/rm_symlink_test.sh.  Not a test itself.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "cowfs.m";
	cowfs: Cowfs;

Cowrevert: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	cowfs = load Cowfs Cowfs->PATH;
	if(cowfs == nil || len args != 2)
		raise "fail:cannot start";
	if((e := cowfs->revert(hd tl args)) != nil)
		raise "fail:" + e;
}
