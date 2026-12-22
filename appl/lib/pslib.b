implement Pslib;

include "sys.m";
	sys: Sys;

include "draw.m";
	draw : Draw;
Image, Display,Rect,Point : import draw;

include "bufio.m";
	bufmod : Bufio;

include "tk.m";
	tk: Tk;
	Toplevel: import tk;

Iobuf : import bufmod;

include "string.m";
	str : String;

include "daytime.m";
	time : Daytime;

include "pslib.m";

# old module declaration.
# this whole thing needs a revamp, so almost all the old external
# linkages have been removed until there's time to do it properly.
#Pslib : module 
#{
#	PATH:		con "/dis/lib/pslib.dis";
#
#	init:	fn(env: ref Draw->Context, t: ref Tk->Toplevel, boxes: int, deb: int): string;
#	getfonts:		fn(input: string): string;
#	preamble:		fn(ioutb: ref Bufio->Iobuf, bbox: Draw->Rect): string;
#	trailer:		fn(ioutb: ref Bufio->Iobuf, pages: int): string;
#	printnewpage:	fn(pagenum: int, end: int, ioutb: ref Bufio->Iobuf);
#	parseTkline:	fn(ioutb: ref Bufio->Iobuf, input: string): string;
#	stats:		fn(): (int, int, int);
#	deffont:		fn(): string;
#	image2psfile:	fn(ioutb: ref Bufio->Iobuf, im: ref Draw->Image, dpi: int) : string;
#};

ASCII,RUNE,IMAGE : con iota;

Iteminfo : adt
{
	itype: int;
	offset: int;		# offset from the start of line.
	width: int;		# width....
	ascent: int;	# ascent of the item
	font: int;		# font 
	line : int;		# line its on
	buf : string;	
};

Lineinfo : adt
{
	xorg: int;
	yorg: int;
	width: int;
	height: int;
	ascent: int;
};


font_arr := array[256] of {* => (-1,"")};
remap := array[20] of (string,string);

PXPI : con 100;
PTPI : con 100;

boxes: int;
debug: int;
totitems: int;
totlines: int;
curfont: int;
def_font: string;
def_font_type: int;
curfonttype: int;
pagestart: int;
ctxt: ref Draw->Context;
t: ref Toplevel;

nomod(s: string)
{
	sys->print("pslib: cannot load %s: %r\n", s);
	raise "fail:bad module";
}

init(bufio: Bufio)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	tk= load Tk Tk->PATH;
	if (tk == nil)
		nomod(Tk->PATH);
	str = load String String->PATH;
	if (str == nil)
		nomod(String->PATH);
	bufmod = bufio;
}


preamble(ioutb: ref Iobuf, bb: Rect)
{
	time = load Daytime Daytime->PATH;
	username := "";
	fd := sys->open("/dev/user", sys->OREAD);
	if(fd != nil) {
		b := array[128] of byte;
		n := sys->read(fd, b, len b);
		b=b[0:n];
		username = string b;
		fd = nil;
	}
	if(bb.max.x == 0 && bb.max.y == 0) {
		bb.max.x = 612;
		bb.max.y = 792;
	}
	ioutb.puts("%!PS-Adobe-3.0\n");
	ioutb.puts(sys->sprint("%%%%Creator: Pslib 1.0 (%s)\n",username));
	ioutb.puts(sys->sprint("%%%%CreationDate: %s\n",time->time()));
	ioutb.puts("%%Pages: (atend) \n");
	ioutb.puts(sys->sprint("%%%%BoundingBox: %d %d %d %d\n", bb.min.x, bb.min.y, bb.max.x, bb.max.y));
	ioutb.puts("%%EndComments\n");
	ioutb.puts("%%BeginProlog\n");
	ioutb.puts("/doimage {\n");
	ioutb.puts("/bps exch def\n");
	ioutb.puts("/width exch def\n");
	ioutb.puts("/height exch def\n");
	ioutb.puts("/xstart exch def\n");
	ioutb.puts("/ystart exch def\n");
	ioutb.puts("/iwidth exch def\n");
	ioutb.puts("/ascent exch def\n");
	ioutb.puts("/iheight exch def\n");
	ioutb.puts("gsave\n");
	if(boxes)
		ioutb.puts("xstart ystart iwidth iheight rectstroke\n");
	# if bps==8, use inferno colormap; else (bps < 8) it's grayscale
	ioutb.puts("bps 8 eq\n");
	ioutb.puts("{\n");
	ioutb.puts("[/Indexed /DeviceRGB 255 \n");
	ioutb.puts("<ffffff ffffaa ffff55 ffff00 ffaaff ffaaaa ffaa55 ffaa00 ff55ff ff55aa ff5555 ff5500\n");
	ioutb.puts("ff00ff ff00aa ff0055 ff0000 ee0000 eeeeee eeee9e eeee4f eeee00 ee9eee ee9e9e ee9e4f\n");
	ioutb.puts("ee9e00 ee4fee ee4f9e ee4f4f ee4f00 ee00ee ee009e ee004f dd0049 dd0000 dddddd dddd93\n");
	ioutb.puts("dddd49 dddd00 dd93dd dd9393 dd9349 dd9300 dd49dd dd4993 dd4949 dd4900 dd00dd dd0093\n");
	ioutb.puts("cc0088 cc0044 cc0000 cccccc cccc88 cccc44 cccc00 cc88cc cc8888 cc8844 cc8800 cc44cc\n");
	ioutb.puts("cc4488 cc4444 cc4400 cc00cc aaffaa aaff55 aaff00 aaaaff bbbbbb bbbb5d bbbb00 aa55ff\n");
	ioutb.puts("bb5dbb bb5d5d bb5d00 aa00ff bb00bb bb005d bb0000 aaffff 9eeeee 9eee9e 9eee4f 9eee00\n");
	ioutb.puts("9e9eee aaaaaa aaaa55 aaaa00 9e4fee aa55aa aa5555 aa5500 9e00ee aa00aa aa0055 aa0000\n");
	ioutb.puts("990000 93dddd 93dd93 93dd49 93dd00 9393dd 999999 99994c 999900 9349dd 994c99 994c4c\n");
	ioutb.puts("994c00 9300dd 990099 99004c 880044 880000 88cccc 88cc88 88cc44 88cc00 8888cc 888888\n");
	ioutb.puts("888844 888800 8844cc 884488 884444 884400 8800cc 880088 55ff55 55ff00 55aaff 5dbbbb\n");
	ioutb.puts("5dbb5d 5dbb00 5555ff 5d5dbb 777777 777700 5500ff 5d00bb 770077 770000 55ffff 55ffaa\n");
	ioutb.puts("4fee9e 4fee4f 4fee00 4f9eee 55aaaa 55aa55 55aa00 4f4fee 5555aa 666666 666600 4f00ee\n");
	ioutb.puts("5500aa 660066 660000 4feeee 49dddd 49dd93 49dd49 49dd00 4993dd 4c9999 4c994c 4c9900\n");
	ioutb.puts("4949dd 4c4c99 555555 555500 4900dd 4c0099 550055 550000 440000 44cccc 44cc88 44cc44\n");
	ioutb.puts("44cc00 4488cc 448888 448844 448800 4444cc 444488 444444 444400 4400cc 440088 440044\n");
	ioutb.puts("00ff00 00aaff 00bbbb 00bb5d 00bb00 0055ff 005dbb 007777 007700 0000ff 0000bb 000077\n");
	ioutb.puts("333333 00ffff 00ffaa 00ff55 00ee4f 00ee00 009eee 00aaaa 00aa55 00aa00 004fee 0055aa\n");
	ioutb.puts("006666 006600 0000ee 0000aa 000066 222222 00eeee 00ee9e 00dd93 00dd49 00dd00 0093dd\n");
	ioutb.puts("009999 00994c 009900 0049dd 004c99 005555 005500 0000dd 000099 000055 111111 00dddd\n");
	ioutb.puts("00cccc 00cc88 00cc44 00cc00 0088cc 008888 008844 008800 0044cc 004488 004444 004400\n");
	ioutb.puts("0000cc 000088 000044 000000>\n");
	ioutb.puts("] setcolorspace\n");
	ioutb.puts("/decodemat [0 255] def\n");
	ioutb.puts("}\n");
	# else, bps != 8
	ioutb.puts("{\n");
	ioutb.puts("[/DeviceGray] setcolorspace\n");
	ioutb.puts("/decodemat [1 0] def\n");
	ioutb.puts("}\n");
	ioutb.puts("ifelse\n");
	ioutb.puts("xstart ystart translate \n");
	ioutb.puts("iwidth iheight scale \n");
	ioutb.puts("<<\n");
	ioutb.puts("/ImageType 1\n");
	ioutb.puts("/Width width \n");
	ioutb.puts("/Height height \n");
	ioutb.puts("/BitsPerComponent bps %bits/sample\n");
	ioutb.puts("/Decode decodemat % Inferno cmap or DeviceGray value\n");
	ioutb.puts("/ImageMatrix [width 0 0 height neg 0 height]\n");
	ioutb.puts("/DataSource currentfile /ASCII85Decode filter\n");
	ioutb.puts(">> \n");
	ioutb.puts("image\n");
	ioutb.puts("grestore\n");
	ioutb.puts("} def\n");
	ioutb.puts("%%EndProlog\n");	
}

trailer(ioutb : ref Iobuf,pages : int)
{
	ioutb.puts("%%Trailer\n%%Pages: "+string pages+"\n%%EOF\n");
}


	

	

writeimage(ioutb: ref Iobuf, im: ref Draw->Image, dpi: int)
{
	r := im.r;
	width := r.dx();
	height := r.dy();
	iwidth := width * 72 / dpi;
	iheight := height * 72 / dpi;
	xstart := 72;
	ystart := 720 - iheight;
	bbox := Rect((xstart,ystart), (xstart+iwidth,ystart+iheight));
	preamble(ioutb, bbox);
	ioutb.puts("%%Page: 1\n%%BeginPageSetup\n");
	ioutb.puts("/pgsave save def\n");
	ioutb.puts("%%EndPageSetup\n");
	bps := im.depth;
	ioutb.puts(sys->sprint("%d 0 %d %d %d %d %d %d doimage\n", iheight, iwidth, ystart, xstart, height, width, bps));
	imagebits(ioutb, im);
	ioutb.puts("pgsave restore\nshowpage\n");
	trailer(ioutb, 1);
	ioutb.flush();
}

imagebits(ioutb: ref Iobuf, im: ref Draw->Image)
{
	if(debug)
		sys->print("imagebits, r=%d %d %d %d, depth=%d\n",
			im.r.min.x, im.r.min.y, im.r.max.x, im.r.max.y, im.depth);
	width:=im.r.dx();
	height:=im.r.dy();
	bps:=im.depth;	# bits per sample
	spb := 1;			# samples per byte
	bitoff := 0;			# bit offset of beginning sample within first byte
	linebytes := width;
	if(bps < 8) {
		spb=8/bps;
		bitoff=(im.r.min.x % spb) * bps;
		linebytes=(bitoff + (width-1)*bps) / 8 + 1;
	}
	arr:=array[linebytes*height] of byte;
	n:=im.readpixels(im.r,arr);
	if(debug)
		sys->print("linebytes=%d, height=%d, readpixels returned %d\n",
			linebytes, height, n);
	if(n < 0) {
		n = len arr;
		for(i := 0; i < n; i++)
			arr[i] = byte 0;
	}
	if(bitoff != 0) {
		# Postscript image wants beginning of line at beginning of byte
		pslinebytes := (width-1)*bps + 1;
		if(debug)
			sys->print("bitoff=%d, pslinebytes=%d\n", bitoff, pslinebytes);
		old:=arr;
		n = pslinebytes*height;
		arr=array[n] of byte;
		a0 := 0;
		o0 := 0;
		for(y := 0; y < height; y++) {
			for(i:=0; i < pslinebytes; i++)
				arr[a0+i] = (old[o0+i]<<bitoff) | (old[o0+i+1]>>(8-bitoff));
			a0 += pslinebytes;
			o0 += linebytes;
		}
	}
	lsf:=0;
	n4 := (n/4)*4;
	for(i:=0;i<n4;i+=4){
		s:=cmap2ascii85(arr[i:i+4]);
		lsf+=len s;
		ioutb.puts(s);
		if (lsf>74){
		  ioutb.puts("\n");
		  lsf=0;
		}
	}
	nrest:=n-n4;
	if(nrest!=0){
		foo:=array[4] of {* => byte 0};
		foo[0:]=arr[n4:n];
		s:=cmap2ascii85(foo);
		if(s=="z")
			s="!!!!!";
		ioutb.puts(s[0:nrest+1]);
	}
	ioutb.puts("~>\n");
	ioutb.flush();
}


cmap2ascii85(arr : array of byte) : string
{
	b := array[4] of {* => big 0};
	for(i:=0;i<4;i++)
		b[i]=big arr[i];
	i1:=(b[0]<<24)+(b[1]<<16)+(b[2]<<8)+b[3];
	c1:=sys->sprint("%c%c%c%c%c",'!'+int ((i1/big (85*85*85*85))%big 85),
					'!'+int ((i1/big (85*85*85))%big 85),
					'!'+int ((i1/big (85*85))% big 85),
					'!'+int ((i1/big 85)% big 85),'!'+int(i1% big 85));
	if (c1=="!!!!!") c1="z";
	return c1;
}
