implement Read;
include "sys.m"; 
	sys: Sys;
include "draw.m";

Read: module {
	init: fn(nil: ref Draw->Context, argv: list of string);
};

usage()
{
	sys->fprint(sys->fildes(2), "usage: read [-[ero] offset] count\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	# usage: read [-[ero] offset] count
	count := Sys->ATOMICIO;
	offset := big 0;
	seeking := -1;
	if (argv != nil)
		argv = tl argv;
	if (argv != nil && hd argv != nil && (hd argv)[0] == '-') {
		if (tl argv == nil)
			usage();
		case hd argv {
		"-o" =>
			seeking = Sys->SEEKSTART;
		"-e" =>
			seeking = Sys->SEEKEND;
		"-r" =>
			seeking = Sys->SEEKRELA;
		* =>
			usage();
		}
		offset = num(hd tl argv, 1);
		argv = tl tl argv;
	}
	if (argv != nil) {
		if (tl argv != nil)
			usage();
		n := num(hd argv, 0);
		if (n > big 16r7FFFFFFF)
			usage();
		count = int n;
	}
	fd := sys->fildes(0);
	if (seeking != -1 && sys->seek(fd, offset, seeking) < big 0) {
		sys->fprint(sys->fildes(2), "read: seek error: %r\n");
		raise "fail:error";
	}
	if (count == 0)
		return;
	buf: array of byte;
	{
		buf = array[count] of byte;
	} exception e {
	"out of memory*" =>
		sys->fprint(sys->fildes(2), "read: %d bytes: %s\n", count, e);
		raise "fail:error";
	}
	n := sys->read(fd, buf, len buf);
	if (n > 0) {
		if (sys->write(sys->fildes(1), buf, n) != n) {
			sys->fprint(sys->fildes(2), "read: write error: %r\n");
			raise "fail:error";
		}
	} else {
		if (n == -1) {
			sys->fprint(sys->fildes(2), "read: read error: %r\n");
			raise "fail:error";
		}
		raise "fail:eof";
	}
}

# decimal, all of it
num(s: string, signed: int): big
{
	i := 0;
	if (signed && s != nil && (s[0] == '-' || s[0] == '+'))
		i++;
	if (i == len s || len s - i > 18)
		usage();
	for (j := i; j < len s; j++)
		if (s[j] < '0' || s[j] > '9')
			usage();
	n := big s[i:];
	if (i && s[0] == '-')
		n = -n;
	return n;
}
