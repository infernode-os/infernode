implement MatrixBadSvc;

#
# For tests/host/matrix_module_test.sh, as /dis/matrix/badsvc.dis: a Matrix
# service module that raises an exception as it starts.
#

include "sys.m";
	sys: Sys;

include "draw.m";

MatrixBadSvc: module
{
	init:	fn(mount: string, outdir: string): string;
	run:	fn();
	shutdown:	fn();
};

init(nil, nil: string): string
{
	raise "bad service";
}

run()
{
}

shutdown()
{
}
