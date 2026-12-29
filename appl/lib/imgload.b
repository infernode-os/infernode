implement Imgload;

#
# imgload - read an image file of any format the system decodes
# (see module/imgload.m).
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "imagefile.m";
	imageremap: Imageremap;

include "imgload.m";

include "pngload.m";
	pngload: Pngload;

display: ref Display;

# Maximum image size for subsampling (shared with pngload)
MAXPIXELS: con 16 * 1024 * 1024;

# Bytes of a file format() looks at: an SVG's <svg can follow an XML
# declaration, a comment and a doctype.
NHEAD: con 512;

Fmt: adt {
	name:	string;
	reader:	string;		# RImagefile, or nil if read here
	exts:	string;		# extensions, each with its dot and a space after
};

fmts := array[] of {
	Fmt("png",	RImagefile->READPNGPATH,	".png "),
	Fmt("jpeg",	RImagefile->READJPGPATH,	".jpg .jpeg .jpe "),
	Fmt("gif",	RImagefile->READGIFPATH,	".gif "),
	Fmt("webp",	RImagefile->READWEBPPATH,	".webp "),
	Fmt("avif",	RImagefile->READAVIFPATH,	".avif "),
	Fmt("svg",	RImagefile->READSVGPATH,	".svg "),
	Fmt("xbm",	RImagefile->READXBMPATH,	".xbm "),
	Fmt("pic",	RImagefile->READPICPATH,	".pic "),
	Fmt("ppm",	nil,	".ppm .pgm "),
	Fmt("bit",	nil,	".bit "),
};

init(d: ref Display)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	display = d;
}

# The colour converter and the PNG decoder, loaded by the first decode
# rather than by init: a program (Xenith) loads imgload at start, and
# may never show an image.
loaded := 0;

loaddecoders()
{
	if(loaded)
		return;
	# Each set only once initialised: Xenith decodes in several
	# processes at once, and another may be using them already.
	ir := load Imageremap Imageremap->PATH;
	if(ir != nil)
		ir->init(display);
	pl := load Pngload Pngload->PATH;
	if(pl != nil)
		pl->init(display);
	(imageremap, pngload, loaded) = (ir, pl, 1);
}

format(head: array of byte, name: string): string
{
	n := len head;
	if(n >= 8 && head[0] == byte 137 && string head[1:4] == "PNG" &&
	   head[4] == byte 13 && head[5] == byte 10 && head[6] == byte 26 && head[7] == byte 10)
		return "png";
	if(n >= 3 && head[0] == byte 16rFF && head[1] == byte 16rD8 && head[2] == byte 16rFF)
		return "jpeg";
	if(n >= 4 && string head[0:4] == "GIF8")
		return "gif";
	if(n >= 12 && string head[0:4] == "RIFF" && string head[8:12] == "WEBP")
		return "webp";
	if(n >= 12 && string head[4:8] == "ftyp" && isavif(head))
		return "avif";
	if(n >= 5 && string head[0:5] == "TYPE=")
		return "pic";
	if(n >= 7 && string head[0:7] == "#define")
		return "xbm";
	if(n >= 2 && head[0] == byte 'P' && (head[1] == byte '2' || head[1] == byte '3' ||
	   head[1] == byte '5' || head[1] == byte '6'))
		return "ppm";
	if(n >= 11 && string head[0:11] == "compressed\n")
		return "bit";
	if(hassvg(head))
		return "svg";

	# The data says nothing: text formats, or a name alone.
	return byext(name);
}

# An ISO BMFF file (MP4, HEIC, AVIF) is AVIF if its major brand or one
# of its compatible brands says so.
isavif(head: array of byte): int
{
	boxlen := (int head[0] << 24) | (int head[1] << 16) | (int head[2] << 8) | int head[3];
	if(boxlen > len head)
		boxlen = len head;
	for(i := 8; i + 4 <= boxlen; i += 4) {
		b := string head[i:i+4];
		if(b == "avif" || b == "avis")
			return 1;
	}
	return 0;
}

# An SVG document: <svg is its first element, after any XML
# declaration, comments and doctype.  (An HTML page with an inline
# <svg is not one.)
hassvg(head: array of byte): int
{
	s := string head;
	i := 0;
	if(len s >= 1 && s[0] == 16rFEFF)
		i++;
	for(;;) {
		while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'))
			i++;
		if(i + 4 <= len s && s[i:i+4] == "<svg")
			return 1;
		end: string;
		if(i + 4 <= len s && s[i:i+4] == "<!--")
			end = "-->";
		else if(i + 2 <= len s && (s[i:i+2] == "<?" || s[i:i+2] == "<!"))
			end = ">";
		else
			return 0;
		j: int;
		for(j = i + 2; j + len end <= len s; j++)
			if(s[j:j+len end] == end)
				break;
		if(j + len end > len s)
			return 0;
		i = j + len end;
	}
}

# A name's extension, lower case, with its dot: "/a/B.PNG" is ".png".
extension(name: string): string
{
	for(i := len name - 1; i >= 0; i--) {
		if(name[i] == '/')
			return nil;
		if(name[i] == '.') {
			ext := name[i:];
			for(j := 1; j < len ext; j++)
				if(ext[j] >= 'A' && ext[j] <= 'Z')
					ext[j] += 'a' - 'A';
			return ext;
		}
	}
	return nil;
}

isimage(name: string): int
{
	return byext(name) != nil;
}

extensions(): string
{
	s := "";
	for(i := 0; i < len fmts; i++)
		s += fmts[i].exts;
	return s[0:len s - 1];
}

# The format a name's extension names.
byext(name: string): string
{
	ext := extension(name);
	if(ext == nil)
		return nil;
	ext += " ";
	for(i := 0; i < len fmts; i++) {
		e := fmts[i].exts;
		for(j := 0; j + len ext <= len e; j++)
			if(e[j:j+len ext] == ext && (j == 0 || e[j-1] == ' '))
				return fmts[i].name;
	}
	return nil;
}

# A fresh instance each time: the decoders keep their state in module
# globals, and two programs (or two of Xenith's windows) can decode at
# once.
reader(fmt: string): (RImagefile, string)
{
	for(i := 0; i < len fmts; i++) {
		if(fmts[i].name != fmt)
			continue;
		if(fmts[i].reader == nil)
			return (nil, fmt + " has no decoder module");
		rd := load RImagefile fmts[i].reader;
		if(rd == nil)
			return (nil, sys->sprint("can't load %s: %r", fmts[i].reader));
		rd->init(bufio);
		return (rd, nil);
	}
	return (nil, "unknown image format " + fmt);
}

readimage(path: string): (ref Image, string)
{
	if(display == nil)
		return (nil, "imgload not initialized");

	# Try native Inferno image format first
	im := display.open(path);
	if(im != nil)
		return (im, nil);

	# The first bytes, to detect the format
	f := sys->open(path, Sys->OREAD);
	if(f == nil)
		return (nil, sys->sprint("can't open %s: %r", path));
	head := array[NHEAD] of byte;
	n := 0;
	while(n < len head && (got := sys->read(f, head[n:], len head - n)) > 0)
		n += got;
	f = nil;

	fd := bufio->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("can't open %s: %r", path));
	return dispatch(fd, head[0:n], path, nil);
}

# Load image from raw bytes
readimagedata(data: array of byte, hint: string): (ref Image, string)
{
	return readimagedataprogressive(data, hint, nil);
}

# Progressive image decode - sends progress updates during decode
readimagedataprogressive(data: array of byte, hint: string,
                         progress: chan of ref ImgProgress): (ref Image, string)
{
	if(display == nil)
		return (nil, "imgload not initialized");
	if(data == nil || len data < 4)
		return (nil, "image data too small");
	n := len data;
	if(n > NHEAD)
		n = NHEAD;
	return dispatch(bufio->aopen(data), data[0:n], hint, progress);
}

# Read an image of whatever format from fd, which begins with head and
# which dispatch closes.  Only a large PNG reports progress; nil
# progress asks for none.
dispatch(fd: ref Iobuf, head: array of byte, hint: string, progress: chan of ref ImgProgress): (ref Image, string)
{
	loaddecoders();
	fmt := format(head, hint);
	if(fmt == nil) {
		fd.close();
		return (nil, "unrecognized image format");
	}
	case fmt {
	"png" =>
		if(pngload == nil)
			break;
		if(progress != nil)
			return pngload->loadpngprogressive(fd, hint, progress);
		return pngload->loadpng(fd, hint);
	"ppm" =>
		return loadppm(fd);
	"bit" =>
		return loadbit(fd);
	}
	return decode(fd, fmt);
}

decode(fd: ref Iobuf, fmt: string): (ref Image, string)
{
	(rd, err) := reader(fmt);
	if(rd == nil) {
		fd.close();
		return (nil, err);
	}
	raw: ref RImagefile->Rawimage;
	{
		(raw, err) = rd->read(fd);
	} exception e {
	"*" =>
		(raw, err) = (nil, e);
	}
	fd.close();
	uf := upper(fmt);
	if(raw == nil){
		if(err != nil && !(len err > len uf && err[0:len uf+1] == uf + ":"))
			err = uf + ": " + err;
		if(err != nil)
			return (nil, err);
		return (nil, uf + " decode failed");
	}

	if(imageremap == nil)
		return (nil, "imageremap not available");

	(im, err2) := imageremap->remap(raw, display, 1);
	if(im == nil){
		if(err2 != nil)
			return (nil, uf + " remap: " + err2);
		return (nil, uf + " conversion failed");
	}
	return (im, nil);
}

# An Inferno image (image(6)), which the draw device reads from a file
# descriptor: the bytes go to it through a pipe.
loadbit(fd: ref Iobuf): (ref Image, string)
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0) {
		fd.close();
		return (nil, sys->sprint("can't make pipe: %r"));
	}
	spawn copyout(fd, p[1]);
	p[1] = nil;
	im := display.readimage(p[0]);
	if(im == nil)
		return (nil, sys->sprint("Inferno image: %r"));
	return (im, nil);
}

copyout(fd: ref Iobuf, out: ref Sys->FD)
{
	buf := array[Sys->ATOMICIO] of byte;
	while((n := fd.read(buf, len buf)) > 0)
		if(sys->write(out, buf, n) != n)
			break;
	fd.close();
}

upper(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'a' && s[i] <= 'z')
			s[i] -= 'a' - 'A';
	return s;
}

# Calculate subsample factor to fit image within limits
calcsubsample(width, height: int): int
{
	# as bigs: the product of two ints from a file's header wraps
	for(factor := 1; factor < 16; factor++)
		if(big (width / factor) * big (height / factor) <= big MAXPIXELS)
			return factor;
	return 16;
}

# The widest and the tallest image taken, as pngload(2) has it
MAXDIM: con 1 << 20;

# The next number of a PPM's header, or of its samples written out: after
# blanks, and comments, from # to the end of the line.  What follows it is
# read, one character.  -1 if there is none.
ppmnum(fd: ref Iobuf): int
{
	while((c := fd.getb()) == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '#')
		if(c == '#')
			while((c = fd.getb()) != '\n')
				if(c < 0)
					return -1;
	if(c < '0' || c > '9')
		return -1;
	v := 0;
	for(; c >= '0' && c <= '9'; c = fd.getb())
		if(v <= MAXDIM)
			v = v*10 + c - '0';
	return v;
}

loadppm(fd: ref Iobuf): (ref Image, string)
{
	(im, err) := readppm(fd);
	fd.close();
	return (im, err);
}

readppm(fd: ref Iobuf): (ref Image, string)
{
	# P6 <width> <height> <maxval> <data>, blanks between them, and one
	# before the data.  Or P3 for ASCII RGB; P5 and P2 are the same for
	# grey (PGM)
	if(fd.getb() != 'P')
		return (nil, "can't read PPM magic");
	magic := fd.getb();
	binary := magic == '6' || magic == '5';
	nch := 3;
	if(magic == '5' || magic == '2')
		nch = 1;

	srcwidth := ppmnum(fd);
	srcheight := ppmnum(fd);
	if(srcwidth <= 0 || srcheight <= 0)
		return (nil, "bad PPM dimensions");
	if(srcwidth > MAXDIM || srcheight > MAXDIM)
		return (nil, sys->sprint("PPM too large: %dx%d", srcwidth, srcheight));
	maxval := ppmnum(fd);
	if(maxval <= 0 || maxval > 255)
		return (nil, "unsupported PPM maxval");
	scale := array[256] of byte;
	for(i := 0; i < len scale; i++)
		if(i < maxval)
			scale[i] = byte ((i*255 + maxval/2) / maxval);
		else
			scale[i] = byte 255;

	# Calculate subsample factor for large images
	subsample := calcsubsample(srcwidth, srcheight);
	dstwidth := srcwidth / subsample;
	dstheight := srcheight / subsample;
	if(dstwidth < 1) dstwidth = 1;
	if(dstheight < 1) dstheight = 1;
	if(big dstwidth * big dstheight > big MAXPIXELS)
		return (nil, sys->sprint("PPM too large: %dx%d", srcwidth, srcheight));

	# Create output image - use RGB24 format
	r := Rect((0, 0), (dstwidth, dstheight));
	im := display.newimage(r, Draw->RGB24, 0, Draw->Black);
	if(im == nil)
		return (nil, "can't allocate image");

	# Read pixel data with subsampling
	srcbpl := srcwidth * nch;  # Source bytes per line
	dstbpl := dstwidth * 3;  # Dest bytes per line
	srcrowdata := array[srcbpl] of byte;
	dstrowdata := array[dstbpl] of byte;

	dsty := 0;
	for(srcy := 0; srcy < srcheight; srcy++){
		if(binary){
			# Binary mode: read full source row
			nread := 0;
			while(nread < srcbpl){
				got := fd.read(srcrowdata[nread:], srcbpl - nread);
				if(got <= 0)
					return (nil, "short read in PPM data");
				nread += got;
			}
		} else {
			# ASCII mode: read space-separated values for full row
			for(x := 0; x < srcbpl; x++){
				v := ppmnum(fd);
				if(v < 0)
					return (nil, "bad or missing PPM data");
				if(v > 255)
					v = 255;
				srcrowdata[x] = byte v;
			}
		}

		# Only process rows we're keeping (subsample vertically)
		if(srcy % subsample == 0 && dsty < dstheight){
			# Subsample horizontally: copy every Nth pixel
			for(dstx := 0; dstx < dstwidth; dstx++){
				srcx := dstx * subsample * nch;
				# PPM stores RGB; RGB24 needs BGR
				dstrowdata[dstx*3 + 0] = scale[int srcrowdata[srcx + nch - 1]];
				dstrowdata[dstx*3 + 1] = scale[int srcrowdata[srcx + nch/2]];
				dstrowdata[dstx*3 + 2] = scale[int srcrowdata[srcx]];
			}

			# Write subsampled row to image
			rowr := Rect((0, dsty), (dstwidth, dsty + 1));
			im.writepixels(rowr, dstrowdata);
			dsty++;
		}
	}

	return (im, nil);
}

# a JPEG's or PNG's EXIF orientation, 1 to 8; 1 (as stored) if it has none
orientation(d: array of byte): int
{
	n := len d;
	if(n > 4 && d[0] == byte 16rFF && d[1] == byte 16rD8) {
		i := 2;
		while(i + 4 <= n && d[i] == byte 16rFF) {
			m := int d[i+1];
			if(m == 16rD8 || m == 16r01 || m >= 16rD0 && m <= 16rD7) {
				i += 2;
				continue;
			}
			if(m == 16rDA || m == 16rD9)
				break;	# the image itself: no more markers
			l := (int d[i+2] << 8) | int d[i+3];
			if(m == 16rE1 && i + 10 <= n && string d[i+4:i+8] == "Exif" && d[i+8] == byte 0 && d[i+9] == byte 0) {
				e := i + 2 + l;
				if(e > n)
					e = n;
				if(e < i + 10)
					return 1;
				return tifforient(d[i+10:e]);
			}
			i += 2 + l;
		}
		return 1;
	}
	if(n > 8 && d[0] == byte 16r89 && string d[1:4] == "PNG") {
		i := 8;
		while(i + 8 <= n) {
			l := (int d[i] << 24) | (int d[i+1] << 16) | (int d[i+2] << 8) | int d[i+3];
			ty := string d[i+4:i+8];
			if(ty == "IDAT" || l < 0 || l > n - i - 8)
				break;	# after the image data, EXIF is ignored (exif-png)
			if(ty == "eXIf")
				return tifforient(d[i+8:i+8+l]);
			i += 12 + l;
		}
	}
	return 1;
}

# the orientation tag (274) of a TIFF header's first directory
tifforient(t: array of byte): int
{
	if(len t < 8)
		return 1;
	le := t[0] == byte 'I';
	ifd := tiffu32(t, 4, le);
	if(ifd < 0 || ifd > len t - 2)
		return 1;
	cnt := tiffu16(t, ifd, le);
	for(k := 0; k < cnt; k++) {
		e := ifd + 2 + 12*k;
		if(e + 12 > len t)
			break;
		if(tiffu16(t, e, le) == 16r112) {
			v := tiffu16(t, e + 8, le);
			if(v >= 1 && v <= 8)
				return v;
			return 1;
		}
	}
	return 1;
}

tiffu16(t: array of byte, i: int, le: int): int
{
	if(le)
		return int t[i] | (int t[i+1] << 8);
	return (int t[i] << 8) | int t[i+1];
}

tiffu32(t: array of byte, i: int, le: int): int
{
	if(le)
		return int t[i] | (int t[i+1] << 8) | (int t[i+2] << 16) | (int t[i+3] << 24);
	return (int t[i] << 24) | (int t[i+1] << 16) | (int t[i+2] << 8) | int t[i+3];
}

# img turned and flipped as EXIF orientation o says, to be upright
orient(img: ref Image, o: int): ref Image
{
	if(img.depth % 8 != 0)
		return nil;
	bpp := img.depth / 8;
	(w, h) := (img.r.dx(), img.r.dy());
	src := array[w*h*bpp] of byte;
	if(img.readpixels(img.r, src) != len src)
		return nil;
	(dw, dh) := (w, h);
	if(o >= 5)
		(dw, dh) = (h, w);
	dst := array[len src] of byte;
	for(y := 0; y < dh; y++)
		for(x := 0; x < dw; x++) {
			(sx, sy) := (x, y);
			case o {
			2 => (sx, sy) = (w-1-x, y);
			3 => (sx, sy) = (w-1-x, h-1-y);
			4 => (sx, sy) = (x, h-1-y);
			5 => (sx, sy) = (y, x);
			6 => (sx, sy) = (y, h-1-x);
			7 => (sx, sy) = (w-1-y, h-1-x);
			8 => (sx, sy) = (w-1-y, x);
			}
			si := (sy*w + sx) * bpp;
			di := (y*dw + x) * bpp;
			dst[di:] = src[si:si+bpp];
		}
	t := display.newimage(Rect((0, 0), (dw, dh)), img.chans, 0, Draw->Nofill);
	if(t == nil)
		return nil;
	t.writepixels(t.r, dst);
	return t;
}
