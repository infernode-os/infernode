implement Take;

#
# take - Matrix service: bring named files into Matrix's own data
#
# service take <mount> <file> ...
#
# Copies each named file of the mount into its output directory when
# the file is first there and again whenever it changes.  A service
# sees its one mount and nothing else, so services that work on one
# another's output mount /tmp/matrix; take is the line that says what
# from outside they may have.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "matrix.m";

Take: module
{
	init:	fn(mount: string, outdir: string): string;
	run:	fn();
	shutdown:	fn();
};

from, out: string;
files: list of string;
running: int;

init(mount: string, outdir: string): string
{
	sys = load Sys Sys->PATH;
	from = mount;
	out = outdir;
	fd := sys->open(outdir + "/params", Sys->OREAD);
	if(fd == nil)
		return "name the files to take after the mount";
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "name the files to take after the mount";
	(nil, words) := sys->tokenize(string buf[0:n], " \t\r\n");
	for(; words != nil; words = tl words){
		w := hd words;
		if(w == "params" || w[0] == '.')
			return w + ": not a name to take";
		for(i := 0; i < len w; i++)
			if(w[i] == '/')
				return w + ": a file of the mount itself, not a path";
		files = w :: files;
	}
	if(files == nil)
		return "name the files to take after the mount";
	running = 1;
	return nil;
}

stamp(file: string): string
{
	(ok, d) := sys->stat(file);
	if(ok < 0)
		return "";
	return sys->sprint("%d %d %bd", d.qid.vers, d.mtime, d.length);
}

run()
{
	nf := len files;
	last := array[nf] of {* => ""};
	while(running){
		i := 0;
		for(l := files; l != nil; l = tl l){
			s := stamp(from + "/" + hd l);
			if(s != "" && s != last[i] && copy(hd l))
				last[i] = s;
			i++;
		}
		for(i = 0; i < 8 && running; i++)
			sys->sleep(250);
	}
}

# the file whole in the old one's place, or not at all
copy(name: string): int
{
	in := sys->open(from + "/" + name, Sys->OREAD);
	if(in == nil)
		return 0;
	tmp := out + "/." + name + ".new";
	fd := sys->create(tmp, Sys->OWRITE, 8r644);
	if(fd == nil)
		return 0;
	buf := array[65536] of byte;
	while((n := sys->read(in, buf, len buf)) > 0)
		if(sys->write(fd, buf, n) != n){
			n = -1;
			break;
		}
	fd = nil;
	if(n < 0){
		sys->remove(tmp);
		return 0;
	}
	sys->remove(out + "/" + name);
	d := sys->nulldir;
	d.name = name;
	if(sys->wstat(tmp, d) < 0){
		sys->remove(tmp);
		return 0;
	}
	return 1;
}

shutdown()
{
	running = 0;
}
