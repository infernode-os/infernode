implement Freq;

#
#	Copyright © 2002 Lucent Technologies Inc.
# 	transliteration of the Plan 9 command; subject to the Lucent Public License 1.02
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "arg.m";

Freq: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

flag := 0;

Fdec, Fhex, Foct, Fchar, Frune: con 1<<iota;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	arg := load Arg Arg->PATH;

	arg->init(args);
	while((c := arg->opt()) != 0)
		case c {
		* =>
			sys->fprint(sys->fildes(2), "freq: unknown option %c\n", c);
			raise "fail:usage";
		'd' =>
			flag |= Fdec;
		'x' =>
			flag |= Fhex;
		'o' =>
			flag |= Foct;
		'c' =>
			flag |= Fchar;
		'r' =>
			flag |= Frune;
		}
	args = arg->argv();
	arg = nil;

	bout := bufio->fopen(sys->fildes(1), Sys->OWRITE);
	if((flag&(Fdec|Fhex|Foct|Fchar)) == 0)
		flag |= Fdec|Fhex|Foct|Fchar;
	if(args == nil){
		freq(sys->fildes(0), "-", bout);
		exit;
	}
	for(; args != nil; args = tl args){
		f := sys->open(hd args, Sys->OREAD);
		if(f == nil){
			sys->fprint(sys->fildes(2), "cannot open %s\n", hd args);
			continue;
		}
		freq(f, hd args, bout);
		f = nil;
	}
}

# counts in planes of 64K runes, made as runes in them are seen:
# a rune is up to U+10FFFF, and a table of them all is 9MB
Plane: con 1<<16;

freq(f: ref Sys->FD, s: string, bout: ref Iobuf)
{
	c: int;

	planes := array[(Sys->Runemax+Plane)/Plane] of array of big;
	bin := bufio->fopen(f, Sys->OREAD);
	for(;;){
		if(flag&Frune)
			c = bin.getc();
		else
			c = bin.getb();
		if(c < 0)
			break;
		p := planes[c/Plane];
		if(p == nil)
			p = planes[c/Plane] = array[Plane] of {* => big 0};
		p[c%Plane]++;
	}
	if(c != Bufio->EOF)
		sys->fprint(sys->fildes(2), "freq: read error on %s: %r\n", s);
	for(pn := 0; pn < len planes; pn++){
		p := planes[pn];
		if(p == nil)
			continue;
		for(j := 0; j < Plane; j++){
			if(p[j] == big 0)
				continue;
			i := pn*Plane + j;
			if(flag&Fdec)
				bout.puts(sys->sprint("%3d ", i));
			if(flag&Foct)
				bout.puts(sys->sprint("%.3o ", i));
			if(flag&Fhex)
				bout.puts(sys->sprint("%.2x ", i));
			if(flag&Fchar)
				if(i <= 16r20 || i >= 16r7f && i < 16ra0 || i > 16rff && !(flag&Frune))
					bout.puts("- ");
				else
					bout.puts(sys->sprint("%c ", i));
			bout.puts(sys->sprint("%8bd\n", p[j]));
		}
	}
	bout.flush();
}
