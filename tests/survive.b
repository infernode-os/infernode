implement Survive;
# experiment: survive [-r] good bad ...: each bad page opened, painted and used, then the good one
include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Rect, Point: import draw;
include "web/dom.m";
include "web/css.m";
include "web/style.m";
include "outlinefont.m";
include "web/fonts.m";
include "web/layout.m";
include "web/page.m";
include "web/browser.m";
	browser: Browser;
	Session: import browser;
Survive: module { init: fn(nil: ref Draw->Context, args: list of string); };
asks := array[2] of {* => 0};
refused := array[2] of {* => 0};
stop := 0;
mark()
{
	fd := sys->open("/prog/"+string sys->pctl(0, nil)+"/ctl", Sys->OWRITE);
	sys->fprint(fd, "restricted");
}
prober(k: int)
{
	while(!stop){
		{
			a := array[4*1024*1024] of byte;
			a = nil;
		} exception { "*" => refused[k]++; }
		asks[k]++;
		sys->sleep(50);
	}
}
marked(k: int, all: int, g: string, l: list of string, done: chan of int)
{
	mark();
	if(k)
		spawn prober(1);
	else if(all >= 0)
		spawn work(g, l, done);
}
init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	args = tl args;
	all := 0;
	if(hd args == "-r"){ all = 1; args = tl args; }
	spawn prober(0);
	spawn marked(1, -1, nil, nil, nil);
	done := chan[1] of int;
	if(all)
		spawn marked(0, 1, hd args, tl args, done);
	else
		spawn work(hd args, tl args, done);
	t := chan[1] of int;
	spawn timer(t);
	alt { <-done => ; <-t => sys->print("R TIMEOUT the browser's process did not finish\n"); }
	fd := sys->open("#c/sysctl", Sys->OWRITE);
	sys->fprint(fd, "halt");
}
timer(t: chan of int) { sys->sleep(260000); t <-= 1; }
say(s: string) { sys->print("R %s\n", s); }
wait(s: ref Session, ms: int): int
{
	t0 := sys->millisec();
	while(s.status != "done" && !(len s.status > 5 && s.status[0:5] == "error") && sys->millisec()-t0 < ms)
		sys->sleep(50);
	return sys->millisec()-t0;
}
work(good: string, bad: list of string, done: chan of int)
{
	disp := Display.allocate(nil);
	browser = load Browser Browser->PATH;
	if((e := browser->init(disp)) != nil)
		say("init "+e);
	s := Session.new(800, 600);
	s.configure("scripts on");
	img := disp.newimage(Rect((0,0),(800,600)), Draw->XRGB32, 0, Draw->White);
	for(; bad != nil; bad = tl bad){
		a0 := array[2] of int; a0[0:] = asks; r0 := array[2] of int; r0[0:] = refused;
		what := "";
		{
			s.open(hd bad);
			w := wait(s, 45000);
			sys->sleep(3000);
			tp := sys->millisec();
			s.paint(img, Point(0,0));
			tp = sys->millisec()-tp;
			tc := sys->millisec();
			s.click(3);
			tc = sys->millisec()-tc;
			what = sys->sprint("load %dms %s; paint %d click %d", w, s.status, tp, tc);
		} exception x { "*" => what += " RAISED "+x; }
		g := "";
		{
			tg := sys->millisec();
			s.open(good);
			wait(s, 20000);
			tx := s.text();
			s.paint(img, Point(0,0));
			ok := "NO";
			for(i := 0; i+5 <= len tx; i++) if(tx[i:i+5] == "hello") ok = "yes";
			g = sys->sprint("good page after: %s (%s) %dms", ok, s.status, sys->millisec()-tg);
		} exception x { "*" => g += " RAISED "+x; }
		n := hd bad;
		for(j := len n - 12; j > 0 && n[j-1] != '/'; j--) ;
		say(sys->sprint("%s: %s | %s | refused: unrestricted app %d/%d, restricted app %d/%d", n[j:len n-11], what, g,
			refused[0]-r0[0], asks[0]-a0[0], refused[1]-r0[1], asks[1]-a0[1]));
	}
	done <-= 1;
}
