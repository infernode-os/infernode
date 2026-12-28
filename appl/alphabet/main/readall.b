implement F2s, Mainmodule;
include "sys.m";
	sys: Sys;
include "draw.m";
include "sh.m";
include "alphabet/reports.m";
	reports: Reports;
		Report, report: import reports;
include "alphabet.m";
	alphabet: Alphabet;
		Value: import alphabet;

F2s: module {};

typesig(): string
{
	return "sf";
}

init()
{
	sys = load Sys Sys->PATH;
	alphabet = load Alphabet Alphabet->PATH;
}

quit()
{
}

run(nil: ref Draw->Context, nil: ref Reports->Report, nil: chan of string,
		nil: list of (int, list of ref Value),
		args: list of ref Value): ref Value
{
	f := (hd args).f().i;
	fd := <-f;
	if(fd == nil){
		sys->pipe(p := array[2] of ref Sys->FD);
		f <-= p[1];
		fd = p[0];
	}
	s: string;
	buf := array[Sys->ATOMICIO] of byte;
	cut := 0;	# bytes of a character that a read's end cut
	while((n := sys->read(fd, buf[cut:], len buf - cut)) > 0){
		whole := sys->utfbytes(buf, cut + n);
		s += string buf[0:whole];
		buf[0:] = buf[whole:cut + n];
		cut += n - whole;
	}
	return ref Value.Vs(s);
}
