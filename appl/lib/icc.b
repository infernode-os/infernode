implement Icc;

#
# icc - see module/icc.m
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "math.m";
	math: Math;
include "bufio.m";
include "imagefile.m";
include "filter.m";
	inflate: Filter;
include "icc.m";

Maxprofile: con 4*1024*1024;	# a matrix profile is a few K; a printer's, a few M
Outbits: con 12;	# the linear value's bits the sRGB curve is looked up by

out: array of byte;	# linear light to an sRGB sample

init()
{
	if(sys != nil)
		return;
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	o := array[(1 << Outbits) + 1] of byte;
	for(i := 0; i < len o; i++) {
		v := real i / real (1 << Outbits);
		if(v <= 0.0031308)
			v *= 12.92;
		else
			v = 1.055 * math->pow(v, 1.0/2.4) - 0.055;
		o[i] = byte int (v * 255.0);
	}
	out = o;
}

ofimage(d: array of byte): ref Xform
{
	init();
	if(len d >= 16 && d[0] == byte 16r89 && tag(d, 1) == "PNG\r")
		for(i := 8; i + 12 <= len d; ) {
			n := be32(d, i);
			if(n < 0 || n > len d - i - 12)
				break;
			case tag(d, i+4) {
			"cICP" =>
				if(n == 4 && d[i+10] == byte 0)
					return cicp(int d[i+8], int d[i+9]);	# (it is over an ICC profile)
			"PLTE" or "IDAT" or "IEND" =>
				n = len d;	# it comes before these
			}
			if(n == len d)
				break;
			i += 12 + n;
		}
	p := profile(d);
	if(p == nil)
		return nil;
	return tosrgb(p);
}

# XYZ (D65) to linear sRGB
FROMXYZ65 := array[] of {
	3.2409699, -1.5373832, -0.4986108,
	-0.9692436, 1.8759675, 0.0415551,
	0.0556301, -0.2039770, 1.0569715,
};

# the colours of ITU-T H.273's code points: those primaries that have
# D65 for white, those transfer functions an image has
cicp(prim, trans: int): ref Xform
{
	xy: array of real;
	case prim {
	1 =>	xy = array[] of {0.640, 0.330, 0.300, 0.600, 0.150, 0.060};	# BT.709, sRGB
	5 =>	xy = array[] of {0.640, 0.330, 0.290, 0.600, 0.150, 0.060};	# BT.601, 625 lines
	6 or 7 =>	xy = array[] of {0.630, 0.340, 0.310, 0.595, 0.155, 0.070};	# and 525
	9 =>	xy = array[] of {0.708, 0.292, 0.170, 0.797, 0.131, 0.046};	# BT.2020
	12 =>	xy = array[] of {0.680, 0.320, 0.265, 0.690, 0.150, 0.060};	# Display P3
	* =>	return nil;
	}
	a := array[256] of int;
	for(i := 0; i < 256; i++) {
		v := real i / 255.0;
		case trans {
		1 or 6 or 14 or 15 =>
			if(v < 0.081)
				v /= 4.5;
			else
				v = math->pow((v + 0.099) / 1.099, 1.0/0.45);
		4 =>	v = math->pow(v, 2.2);
		5 =>	v = math->pow(v, 2.8);
		8 =>	;
		13 =>
			if(v <= 0.04045)
				v /= 12.92;
			else
				v = math->pow((v + 0.055) / 1.055, 2.4);
		16 =>
			# PQ: light to 10000 cd/m2, white at 203 (BT.2408)
			e := math->pow(v, 32.0/2523.0);
			t := e - 0.8359375;
			if(t < 0.0)
				t = 0.0;
			v = math->pow(t / (18.8515625 - 18.6875 * e), 8192.0/1305.0) * 10000.0 / 203.0;
			if(v > 1.0)
				v = 1.0;
		* =>	return nil;
		}
		a[i] = int (v * real One);
	}
	# each primary's XYZ for a luminance of 1, then so much of each as
	# makes white
	p := array[3] of array of real;
	for(i = 0; i < 3; i++) {
		(x, y) := (xy[2*i], xy[2*i+1]);
		p[i] = array[] of {x/y, 1.0, (1.0 - x - y)/y};
	}
	w := array[] of {0.95047, 1.0, 1.08883};
	d := det(p[0], p[1], p[2]);
	k := array[] of {det(w, p[1], p[2]) / d, det(p[0], w, p[2]) / d, det(p[0], p[1], w) / d};
	m := array[9] of int;
	for(r := 0; r < 3; r++)
		for(c := 0; c < 3; c++) {
			v := 0.0;
			for(j := 0; j < 3; j++)
				v += FROMXYZ65[r*3 + j] * p[c][j] * k[c];
			m[r*3 + c] = int (v * real One);
		}
	q := ref Xform(array[] of {a, a, a}, m);
	if(same(q))
		return nil;
	return q;
}

det(a, b, c: array of real): real
{
	return a[0]*(b[1]*c[2] - b[2]*c[1]) - b[0]*(a[1]*c[2] - a[2]*c[1]) + c[0]*(a[1]*b[2] - a[2]*b[1]);
}

profile(d: array of byte): array of byte
{
	init();
	if(len d < 16)
		return nil;
	if(d[0] == byte 16r89 && tag(d, 1) == "PNG\r")
		return pngprofile(d);
	if(d[0] == byte 16rFF && d[1] == byte 16rD8)
		return jpegprofile(d);
	if(tag(d, 0) == "RIFF" && tag(d, 8) == "WEBP")
		return webpprofile(d);
	return nil;
}

pngprofile(d: array of byte): array of byte
{
	for(i := 8; i + 12 <= len d; ) {
		n := be32(d, i);
		if(n < 0 || n > len d - i - 12)
			return nil;
		case tag(d, i+4) {
		"iCCP" =>
			c := d[i+8:i+8+n];
			# a name of at most 79 bytes, NUL, the method, a zlib stream
			for(j := 0; j < n && j < 80 && c[j] != byte 0; j++)
				;
			if(j + 2 >= n || c[j] != byte 0 || c[j+1] != byte 0)
				return nil;
			return unzip(c[j+2:]);
		"PLTE" or "IDAT" or "IEND" =>
			return nil;	# it comes before these
		}
		i += 12 + n;
	}
	return nil;
}

# in APP2 markers, each "ICC_PROFILE", its number from 1 and their count
jpegprofile(d: array of byte): array of byte
{
	parts: array of array of byte;
	total := 0;
	for(i := 2; i + 4 <= len d && d[i] == byte 16rFF; ) {
		m := int d[i+1];
		if(m == 16rFF) {
			i++;
			continue;
		}
		if(m == 16r01 || m >= 16rD0 && m <= 16rD8) {
			i += 2;
			continue;
		}
		if(m == 16rDA || m == 16rD9)
			break;
		n := (int d[i+2] << 8) | int d[i+3];
		if(n < 2 || n > len d - i - 2)
			break;
		if(m == 16rE2 && n >= 16 && string d[i+4:i+15] == "ICC_PROFILE" && d[i+15] == byte 0) {
			(k, cnt) := (int d[i+16], int d[i+17]);
			if(parts == nil)
				parts = array[cnt] of array of byte;
			if(k < 1 || k > len parts || cnt != len parts || parts[k-1] != nil)
				return nil;
			parts[k-1] = d[i+18:i+2+n];
			total += n - 16;
		}
		i += 2 + n;
	}
	if(parts == nil || total > Maxprofile)
		return nil;
	p := array[total] of byte;
	o := 0;
	for(k := 0; k < len parts; k++) {
		if(parts[k] == nil)
			return nil;
		p[o:] = parts[k];
		o += len parts[k];
	}
	return p;
}

webpprofile(d: array of byte): array of byte
{
	for(i := 12; i + 8 <= len d; ) {
		n := (int d[i+7] << 24) | (int d[i+6] << 16) | (int d[i+5] << 8) | int d[i+4];
		if(n < 0 || n > len d - i - 8)
			return nil;
		if(tag(d, i) == "ICCP")
			return d[i+8:i+8+n];
		i += 8 + n + (n & 1);
	}
	return nil;
}

unzip(d: array of byte): array of byte
{
	if(inflate == nil) {
		inflate = load Filter Filter->INFLATEPATH;
		if(inflate == nil)
			return nil;
		inflate->init();
	}
	rq := inflate->start("z");
	got: list of array of byte;
	total := 0;
	i := 0;
	for(;;) pick m := <-rq {
	Fill =>
		n := len m.buf;
		if(n > len d - i)
			n = len d - i;
		m.buf[0:] = d[i:i+n];
		i += n;
		m.reply <-= n;
	Result =>
		total += len m.buf;
		if(total > Maxprofile) {
			m.reply <-= -1;
			return nil;
		}
		b := array[len m.buf] of byte;
		b[0:] = m.buf;
		got = b :: got;
		m.reply <-= 0;
	Finished =>
		r := array[total] of byte;
		for(; got != nil; got = tl got) {
			total -= len hd got;
			r[total:] = hd got;
		}
		return r;
	Error =>
		return nil;
	}
}

# the profile connection space's XYZ (D50) to linear sRGB
FROMXYZ := array[] of {
	3.1341359, -1.6172206, -0.4906603,
	-0.9787955, 1.9162544, 0.0334427,
	0.0719554, -0.2289769, 1.4053860,
};

tosrgb(p: array of byte): ref Xform
{
	init();
	if(len p < 132 || tag(p, 36) != "acsp" || tag(p, 16) != "RGB " || tag(p, 20) != "XYZ ")
		return nil;
	n := be32(p, 128);
	if(n < 0 || n > (len p - 132) / 12)
		return nil;
	xyz := array[3] of array of real;
	lin := array[3] of array of int;
	for(i := 0; i < n; i++) {
		e := 132 + 12*i;
		(o, l) := (be32(p, e+4), be32(p, e+8));
		if(o < 0 || l < 8 || o > len p || l > len p - o)
			continue;
		t := p[o:o+l];
		case tag(p, e) {
		"rXYZ" =>	xyz[0] = xyzof(t);
		"gXYZ" =>	xyz[1] = xyzof(t);
		"bXYZ" =>	xyz[2] = xyzof(t);
		"rTRC" =>	lin[0] = curve(t);
		"gTRC" =>	lin[1] = curve(t);
		"bTRC" =>	lin[2] = curve(t);
		}
	}
	for(i = 0; i < 3; i++)
		if(xyz[i] == nil || lin[i] == nil)
			return nil;
	m := array[9] of int;
	for(r := 0; r < 3; r++)
		for(c := 0; c < 3; c++) {
			v := 0.0;
			for(k := 0; k < 3; k++)
				v += FROMXYZ[r*3 + k] * xyz[c][k];
			if(v < -8.0 || v > 8.0)
				return nil;
			m[r*3 + c] = int (v * real One);
		}
	x := ref Xform(lin, m);
	if(same(x))
		return nil;
	return x;
}

# linear sRGB to linear Display P3
TOP3 := array[] of {
	0.8224619687, 0.1775380313, 0.0,
	0.0331941989, 0.9668058011, 0.0,
	0.0170826307, 0.0723974407, 0.9105199286,
};

top3(x: ref Xform): ref Xform
{
	m := array[9] of int;
	for(r := 0; r < 3; r++)
		for(c := 0; c < 3; c++) {
			v := 0.0;
			for(k := 0; k < 3; k++)
				v += TOP3[r*3 + k] * real x.m[k*3 + c];
			m[r*3 + c] = int v;
		}
	return ref Xform(x.lin, m);
}

# whether nothing changes by more than a level or two
same(x: ref Xform): int
{
	V := array[] of {0, 51, 102, 153, 204, 255};
	for(r := 0; r < len V; r++)
		for(g := 0; g < len V; g++)
			for(b := 0; b < len V; b++) {
				(r1, g1, b1) := convert(x, V[r], V[g], V[b]);
				if(far(r1, V[r]) || far(g1, V[g]) || far(b1, V[b]))
					return 0;
			}
	return 1;
}

far(a, b: int): int
{
	return a - b > 2 || b - a > 2;
}

convert(x: ref Xform, r, g, b: int): (int, int, int)
{
	m := x.m;
	(lr, lg, lb) := (x.lin[0][r], x.lin[1][g], x.lin[2][b]);
	return (level(m[0]*lr + m[1]*lg + m[2]*lb), level(m[3]*lr + m[4]*lg + m[5]*lb), level(m[6]*lr + m[7]*lg + m[8]*lb));
}

# a linear value, 28 bits of fraction, as an sRGB sample
level(v: int): int
{
	v = (v + (1 << (27 - Outbits))) >> (28 - Outbits);
	if(v <= 0)
		return 0;
	if(v >= 1 << Outbits)
		return 255;
	return int out[v];
}

apply(x: ref Xform, raw: ref RImagefile->Rawimage)
{
	if(x == nil)
		return;
	case raw.chandesc {
	RImagefile->CRGB1 =>
		m := raw.cmap;
		for(i := 0; i + 2 < len m; i += 3) {
			(r, g, b) := convert(x, int m[i], int m[i+1], int m[i+2]);
			(m[i], m[i+1], m[i+2]) = (byte r, byte g, byte b);
		}
	RImagefile->CRGB or RImagefile->CRGBA =>
		if(raw.nchans < 3)
			return;
		(rs, gs, bs) := (raw.chans[0], raw.chans[1], raw.chans[2]);
		if(rs == gs) {
			# a grey picture's one plane, three times
			rs = array[len rs] of byte;
			rs[0:] = raw.chans[0];
			gs = array[len rs] of byte;
			gs[0:] = rs;
			bs = array[len rs] of byte;
			bs[0:] = rs;
			(raw.chans[0], raw.chans[1], raw.chans[2]) = (rs, gs, bs);
		}
		n := len rs;
		if(len gs < n || len bs < n)
			return;
		# neighbours are often alike
		(pr, pg, pb) := (byte 0, byte 0, byte 0);
		(r, g, b) := convert(x, 0, 0, 0);
		for(i := 0; i < n; i++) {
			if(rs[i] != pr || gs[i] != pg || bs[i] != pb) {
				(pr, pg, pb) = (rs[i], gs[i], bs[i]);
				(r, g, b) = convert(x, int pr, int pg, int pb);
			}
			rs[i] = byte r;
			gs[i] = byte g;
			bs[i] = byte b;
		}
	}
}

# an XYZType's first colour
xyzof(t: array of byte): array of real
{
	if(len t < 20 || tag(t, 0) != "XYZ ")
		return nil;
	return array[] of {s15(t, 8), s15(t, 12), s15(t, 16)};
}

# a curve as the linear value, 0 to One, of each of 256 samples
curve(t: array of byte): array of int
{
	if(len t < 12)
		return nil;
	a := array[256] of int;
	case tag(t, 0) {
	"curv" =>
		n := be32(t, 8);
		if(n < 0 || n > (len t - 12) / 2)
			return nil;
		for(i := 0; i < 256; i++) {
			v := real i / 255.0;
			case n {
			0 =>
				;
			1 =>
				v = math->pow(v, real be16(t, 12) / 256.0);
			* =>
				at := v * real (n - 1);
				k := int math->floor(at);
				if(k >= n - 1)
					v = real be16(t, 12 + 2*(n-1)) / 65535.0;
				else {
					f := at - real k;
					v = (real be16(t, 12 + 2*k) * (1.0 - f) + real be16(t, 14 + 2*k) * f) / 65535.0;
				}
			}
			a[i] = int (v * real One);
		}
	"para" =>
		# ICC.1 §10.18: a power, with 0 to 4 of its forms' constants more
		kind := be16(t, 8);
		if(kind > 4)
			return nil;
		np := (array[] of {1, 3, 4, 5, 7})[kind];
		if(len t < 12 + 4*np)
			return nil;
		q := array[7] of {* => 0.0};
		for(i := 0; i < np; i++)
			q[i] = s15(t, 12 + 4*i);
		(g, pa, pb, pc, pd, pe, pf) := (q[0], q[1], q[2], q[3], q[4], q[5], q[6]);
		if(kind == 0)
			pa = 1.0;
		if(g <= 0.0 || (kind == 1 || kind == 2) && pa == 0.0)
			return nil;
		for(i = 0; i < 256; i++) {
			x := real i / 255.0;
			v := 0.0;
			low := x < pd;
			if(kind == 0)
				low = 0;
			else if(kind <= 2)
				low = x < -pb / pa;
			if(low)
				case kind {
				1 =>	v = 0.0;
				2 =>	v = pc;
				* =>	v = pc * x + pf;
				}
			else {
				y := pa * x + pb;
				if(y > 0.0)
					v = math->pow(y, g);
				case kind {
				2 =>	v += pc;
				4 =>	v += pe;
				}
			}
			if(v < 0.0)
				v = 0.0;
			if(!(v <= 1.0))
				v = 1.0;
			a[i] = int (v * real One);
		}
	* =>
		return nil;
	}
	return a;
}

s15(t: array of byte, i: int): real
{
	return real be32(t, i) / 65536.0;
}

be32(d: array of byte, i: int): int
{
	v := (int d[i] << 24) | (int d[i+1] << 16) | (int d[i+2] << 8) | int d[i+3];
	if(d[i] >= byte 16r80 && v > 0)
		v -= 1 << 32;
	return v;
}

be16(d: array of byte, i: int): int
{
	return (int d[i] << 8) | int d[i+1];
}

# four bytes, as text
tag(d: array of byte, i: int): string
{
	s := "";
	for(k := 0; k < 4; k++)
		s[k] = int d[i+k];
	return s;
}
