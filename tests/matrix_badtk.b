implement MatrixBadTk;

#
# For tests/host/matrix_module_test.sh, as /dis/matrix/badtk.dis: a Matrix
# Tk display module that raises an exception in its update.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "tk.m";
	tk: Tk;

MatrixBadTk: module
{
	init:	fn(top: ref Tk->Toplevel, prefix, mount: string): string;
	resize:	fn(r: Draw->Rect);
	update:	fn(): int;
	retheme:	fn();
	shutdown:	fn();
};

init(top: ref Tk->Toplevel, prefix, nil: string): string
{
	sys = load Sys Sys->PATH;
	tk = load Tk Tk->PATH;
	tk->cmd(top, "button " + prefix + ".b -text {still here}");
	tk->cmd(top, "pack " + prefix + ".b");
	return nil;
}

resize(nil: Draw->Rect)
{
}

update(): int
{
	l: list of int;
	return hd l;
}

retheme()
{
}

shutdown()
{
}
