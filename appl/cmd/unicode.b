implement Unicode;

include "sys.m";
sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;


Unicode: module
{
	init: fn(c: ref Draw->Context, v: list of string);
};

usage: con "unicode { [-t] hex hex ... | hexmin-hexmax ... | [-n] char ... }";
hex: con "0123456789abcdefABCDEF";
numout:= 0;
text:= 0;
out: ref Bufio->Iobuf;
stderr: ref sys->FD;

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;

	stderr = sys->fildes(2);

	if(bufio == nil){
		sys->fprint(stderr, "unicode: can't load %s: %r\n", Bufio->PATH);
		raise "fail:load";
	}

	if(argv != nil)
		argv = tl argv;
	for(; argv != nil; argv = tl argv){
		s := hd argv;
		if(len s < 2 || s[0] != '-')
			break;
		if(s == "--"){
			argv = tl argv;
			break;
		}
		for(i := 1; i < len s; i++)
			case s[i] {
			'n' =>
				numout = 1;
			't' =>
				text = 1;
			* =>
				badusage();
			}
	}
	if(argv == nil || hd argv == nil)
		badusage();

	out = bufio->fopen(sys->fildes(1), Bufio->OWRITE);

	if(!numout && len hd argv > 1 && oneof(hd argv, '-'))
		range(argv);
	else if(numout || oneof(hex, (hd argv)[0]) == 0)
		nums(argv);
	else
		chars(argv);
	if(out.flush() == Bufio->ERROR){
		sys->fprint(stderr, "unicode: write error: %r\n");
		status = "write error";
	}
	if(status != nil)
		raise "fail:" + status;
}

status: string;

badusage()
{
	sys->fprint(stderr, "usage: %s\n", usage);
	raise "fail:usage";
}

# the hexadecimal number s begins with, and the rest; -1 if it begins with none
hexnum(s: string): (int, string)
{
	n := 0;
	for(i := 0; i < len s && oneof(hex, s[i]); i++){
		c := s[i];
		if(c <= '9')
			c -= '0';
		else
			c = (c | 16r20) - 'a' + 10;
		n = n*16 + c;
		if(n > Sys->Runemax)
			return (-1, nil);
	}
	if(i == 0)
		return (-1, nil);
	return (n, s[i:]);
}

oneof(s: string, c: int): int
{
	for(i:=0; i<len s; i++)
		if(s[i] == c)
			return 1;
	return 0;
}

badrange(q: string)
{
	sys->fprint(stderr, "unicode: bad range %s\n", q);
	status = "bad range";
}

range(argv: list of string)
{
	min, max: int;

	while(argv != nil){
		q := hd argv;
		(min, q) = hexnum(q);
		if(min<0 || len q==0 || q[0]!='-'){
			badrange(hd argv);
			return;
		}
		q = q[1:];
		(max, q) = hexnum(q);
		if(max<0 || max<min || len q>0){
			badrange(hd argv);
			return;
		}
		i := 0;
		do{
			out.puts(sys->sprint("%.4x %c", min, min));
			i++;
			if(min==max || (i&7)==0)
				out.puts("\n");
			else
				out.puts("\t");
			min++;
		}while(min<=max);
		argv = tl argv;
	}
}


nums(argv: list of string)
{
	while(argv != nil){
		q := hd argv;
		for(i:=0; i<len q; i++)
			out.puts(sys->sprint("%.4x\n", q[i]));
		argv = tl argv;
	}
}

badvalue(s: string)
{
	sys->fprint(stderr, "unicode: bad unicode value %s\n", s);
	status = "bad value";
}

chars(argv: list of string)
{
	m: int;

	while(argv != nil){
		q := hd argv;
		(m, q) = hexnum(q);
		if(m<0 || len q>0){
			badvalue(hd argv);
			return;
		}
		out.puts(sys->sprint("%c", m));
		if(!text)
			out.puts("\n");
		argv = tl argv;
	}
}
