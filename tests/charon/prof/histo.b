implement Histo;
include "sys.m"; sys: Sys;
include "draw.m";
Histo: module { init: fn(nil: ref Draw->Context, args: list of string); };
rd(f: string): string { fd := sys->open(f, Sys->OREAD); b := array[256] of byte; n := sys->read(fd, b, len b); if(n <= 0) return ""; return string b[0:n]; }
init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	fd := sys->open("/prof", Sys->OREAD);
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0) break;
		for(i := 0; i < n; i++) if(d[i].name != "ctl"){
			p := "/prof/" + d[i].name;
			sys->print("== %s %s\n", rd(p+"/name"), rd(p+"/path"));
			h := sys->open(p+"/histogram", Sys->OREAD);
			b := array[64] of byte;
			while((m := sys->read(h, b, len b)) > 0) sys->print("%s\n", string b[0:m]);
		}
	}
}
