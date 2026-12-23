implement Imgrestrict;
# experiment: a restricted process fills the image pool while another runs
include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect: import draw;
Imgrestrict: module { init: fn(nil: ref Draw->Context, args: list of string); };
init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	c := chan of int;
	fd := sys->open("/prog/"+string sys->pctl(0, nil)+"/ctl", Sys->OWRITE);
	spawn busy();
	spawn busy();
	sys->fprint(fd, "restricted");
	spawn fill(c);
	n := <-c;
	sys->print("a restricted process got %d images of 500K\n", n);
	b := array[4096] of byte;
	m := sys->open("/dev/memory", Sys->OREAD);
	k := sys->read(m, b, len b);
	sys->print("%s", string b[0:k]);
	sys->fprint(sys->open("#c/sysctl", Sys->OWRITE), "halt");
}
x := 0;
busy() { for(;;) x++; }
keep: list of ref Image;
fill(c: chan of int)
{
	d := Display.allocate(nil);
	n := 0;
	for(;;){
		i := d.newimage(Rect((0,0),(500,250)), Draw->XRGB32, 0, Draw->White);
		if(i == nil) break;
		keep = i :: keep;
		n++;
	}
	c <-= n;
}
