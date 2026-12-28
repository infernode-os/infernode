#
# bit2gif -
#
# A simple command line utility for converting inferno bitmaps
# to gif images.
#
# Craig Newell, Jan. 1999	CraigN@cheque.uq.edu.au
#
implement bit2gif;

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Chans: import draw;
include "string.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "imagefile.m";

bit2gif : module
{
	init: fn(ctx: ref Draw->Context, argv: list of string);
};

usage()
{
	sys->print("usage: bit2gif <inferno bitmap>\n");
	exit;
}	

init(ctx: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;

	# check arguments
	if (argv == nil) 
		usage();
	argv = tl argv;
	if (argv == nil)
		usage();
	s := hd argv;
	if (len s && s[0] == '-')
		usage();

	# load the modules	
	str := load String String->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	imgfile := load WImagefile WImagefile->WRITEGIFPATH;
	if(imgfile == nil){
		sys->fprint(sys->fildes(2), "cannot load %s: %r\n", WImagefile->WRITEGIFPATH);
		raise "fail:load";
	}
	imgfile->init(bufio);

	# open the display
	display: ref Draw->Display;
	if (ctx == nil) {
		display = Display.allocate(nil);
	} else {
		display = ctx.display;
	}

	# process all the files 
	bad := 0;
	while (argv != nil) {
	
		# get the filenames		
		bit_name := hd argv;
		gif_name := rename(str, bit_name, ".bit", ".gif");

		# load inferno bitmap
		img := display.open(bit_name);
		if (img == nil) {
			sys->fprint(sys->fildes(2), "bit2gif: unable to read <%s>: %r\n", bit_name);
			bad = 1;
		} else if (!grey(img)) {
			# before the file is made: it may be the GIF this came from
			sys->fprint(sys->fildes(2), "bit2gif: %s: %s is not a kind of picture it writes\n",
				bit_name, img.chans.text());
			bad = 1;
		} else {
			# save as gif
			o := bufio->create(gif_name, Bufio->OWRITE, 8r644);
			if (o == nil) {
				sys->fprint(sys->fildes(2), "bit2gif: unable to create <%s>: %r\n", gif_name);
				bad = 1;
			} else {
				err := imgfile->writeimage(o, img);
				if (err == nil && o.flush() < 0)
					err = sys->sprint("%r");
				o.close();
				if (err != nil) {
					sys->fprint(sys->fildes(2), "bit2gif: %s: %s\n", bit_name, err);
					bad = 1;
				}
			}
		}

		# next argument
		argv = tl argv;
	}
	if (bad)
		raise "fail:error";
}

# the kinds writegif takes
grey(img: ref Draw->Image): int
{
	case img.chans.text() {
	"k1" or "k2" or "k4" or "k8" or "m8" =>
		return 1;
	}
	return 0;
}

# name with its extension, from the first ext in the file's own name
# (not in a directory's), changed to new
rename(str: String, name, ext, new: string): string
{
	(dir, file) := str->splitr(name, "/");
	(base, nil) := str->splitstrl(file, ext);
	return dir + base + new;
}
