implement Dcr;

include "sys.m";
	sys: Sys;
include "draw.m";
include "sh.m";

Dcr: module {
	init: fn(nil:ref Draw->Context, nil: list of string);
};

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	buf := array[256] of byte;
	
	stdin := sys->fildes(0);
	rd: while((n := sys->read(stdin, buf, len buf)) > 0){
		p := buf[:n];
		loop: while (len p > 0){
			for(i:=0; i < len p; i++){
				if(int(p[i]) == '
'){
					put(p[0:i]);
					if((i+1) == len p)
						continue rd;
					p = p[i+1:];
					continue loop;
				}
			}
			put(p);
			continue rd;
		}
	}
	if(n < 0)
		fail("read");
}

put(b: array of byte)
{
	if(sys->write(sys->fildes(1), b, len b) != len b)
		fail("write");
}

fail(what: string)
{
	sys->fprint(sys->fildes(2), "dcr: %s error: %r\n", what);
	raise "fail:" + what + " error";
}
