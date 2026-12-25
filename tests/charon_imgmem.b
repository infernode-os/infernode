implement CharonImgmem;

#
# A page painted while every byte of the image memory is held, then with
# it let go (tests/host/charon_imgmem_test.sh, in an emulator with a
# small image pool).  "ok", or "fail: why".  A colour whose image was
# refused was nil, and kept: text and boxes in it were black ever after.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Rect, Point, Image: import draw;
include "web/dom.m";
include "web/css.m";
include "web/style.m";
include "outlinefont.m";
include "web/fonts.m";
include "web/layout.m";
include "animimage.m";
include "web/page.m";
	page: Page;
	Pg: import page;

CharonImgmem: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	page = load Page Page->PATH;
	display := Display.allocate(nil);
	if(display == nil || page == nil || page->init(display) != nil) {
		sys->print("fail: no display or no page(2): %r\n");
		return;
	}
	(p, err) := page->open(hd tl args, 400, 300);
	if(p == nil) {
		sys->print("fail: open: %s\n", err);
		return;
	}
	img := display.newimage(Rect((0, 0), (400, 300)), Draw->XRGB32, 0, Draw->White);
	if(img == nil) {
		sys->print("fail: no image to paint in\n");
		return;
	}
	held: list of ref Image;
	n := 0;
	for(size := 256; size > 0; size /= 2)
		while((i := display.newimage(Rect((0, 0), (size, size)), Draw->GREY8, 0, Draw->Nofill)) != nil) {
			held = i :: held;
			n++;
		}
	{
		p.paint(img, Point(0, 0));
	} exception e {
	"*" =>
		sys->print("fail: painted with no image memory (%d images held): %s\n", n, e);
		return;
	}
	held = nil;
	{
		p.paint(img, Point(0, 0));
	} exception e {
	"*" =>
		sys->print("fail: painted once there is memory: %s\n", e);
		return;
	}
	# the page's red text, and its green box, are in their colours
	(red, green) := (0, 0);
	b := array[400*300*4] of byte;
	img.readpixels(img.r, b);
	for(k := 0; k < len b; k += 4) {
		(bl, g, r) := (int b[k], int b[k+1], int b[k+2]);
		if(r > 200 && g < 60 && bl < 60)
			red++;
		if(g > 200 && r < 60 && bl < 60)
			green++;
	}
	if(red < 50 || green < 1000)
		sys->print("fail: %d red pixels and %d green once there is memory\n", red, green);
	else
		sys->print("ok %d images held\n", n);
}
