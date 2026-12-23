implement Unmount;

include "sys.m";
include "draw.m";

FD: import Sys;
Context: import Draw;

Unmount: module
{
	init:	fn(ctxt: ref Context, argv: list of string);
};

sys: Sys;
stderr: ref FD;

usage()
{
	sys->fprint(stderr, "usage: unmount [source] target\n");
	raise "fail:usage";
}

init(nil: ref Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);

	if(argv != nil)
		argv = tl argv;
	r: int;
	case len argv {
	1 =>
		r = sys->unmount(nil, hd argv);
	2 =>
		r = sys->unmount(hd argv, hd tl argv);
	* =>
		usage();
	}
	# its status was that of an unmount that had been done: a script
	# that took something out of its name space could not tell
	if(r < 0){
		sys->fprint(stderr, "unmount: %r\n");
		raise "fail:unmount";
	}
}
