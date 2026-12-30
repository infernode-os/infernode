implement IccTest;

#
# icc(2): images with colour profiles, as sRGB, against LittleCMS's
# answers (tests/imgload/mkicc.py makes the files and the tables)
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
include "imagefile.m";
include "icc.m";
	icc: Icc;
include "testing.m";
	testing: Testing;
	T: import testing;

IccTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/icc_test.b";
DIR: con "/tests/imgload/";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

V := array[] of {0, 40, 128, 153, 200, 255};

# every colour of V's levels, by LittleCMS: relative colorimetric to sRGB
P3 := array[] of {
	0,0,0, 0,0,42, 0,0,134, 0,0,160, 0,0,209, 0,0,255,
	0,41,0, 0,41,40, 0,41,133, 0,41,159, 0,41,208, 0,41,255,
	0,130,0, 0,130,19, 0,130,129, 0,130,156, 0,130,206, 0,130,255,
	0,156,0, 0,156,0, 0,156,127, 0,156,154, 0,156,205, 0,156,255,
	0,204,0, 0,204,0, 0,204,121, 0,204,150, 0,204,202, 0,204,255,
	0,255,0, 0,255,0, 0,255,111, 0,255,142, 0,255,197, 0,255,255,
	45,0,0, 45,0,42, 45,0,134, 45,0,160, 45,0,208, 45,0,255,
	40,40,0, 40,40,40, 40,40,133, 40,40,159, 40,40,208, 40,40,255,
	0,130,0, 0,130,18, 0,130,129, 0,130,156, 0,130,206, 0,130,255,
	0,156,0, 0,156,0, 0,156,127, 0,156,154, 0,156,205, 0,156,255,
	0,204,0, 0,204,0, 0,204,121, 0,204,150, 0,204,202, 0,204,255,
	0,255,0, 0,255,0, 0,255,111, 0,255,142, 0,255,197, 0,255,255,
	141,0,0, 141,0,38, 141,0,133, 141,0,159, 141,0,208, 141,0,255,
	139,30,0, 139,30,36, 139,30,132, 139,30,158, 139,30,208, 139,30,255,
	128,128,0, 128,128,7, 128,128,128, 128,128,155, 128,128,205, 128,128,255,
	121,154,0, 121,154,0, 121,154,126, 121,154,153, 121,154,204, 121,154,255,
	103,202,0, 103,202,0, 103,202,120, 103,202,149, 103,202,201, 103,202,255,
	56,255,0, 56,255,0, 56,255,109, 56,255,141, 56,255,196, 56,255,255,
	168,0,0, 168,0,35, 168,0,132, 168,0,158, 168,0,208, 168,0,255,
	167,23,0, 167,23,33, 167,23,132, 167,23,158, 167,23,207, 167,23,255,
	158,127,0, 158,127,0, 158,127,127, 158,127,155, 158,127,205, 158,127,255,
	153,153,0, 153,153,0, 153,153,125, 153,153,153, 153,153,204, 153,153,255,
	140,202,0, 140,202,0, 140,202,119, 140,202,148, 140,202,201, 140,202,255,
	113,255,0, 113,255,0, 113,255,109, 113,255,141, 113,255,196, 113,255,255,
	219,0,0, 219,0,29, 219,0,131, 219,0,157, 219,0,207, 219,0,255,
	218,0,0, 218,0,26, 218,0,130, 218,0,157, 218,0,207, 218,0,255,
	212,124,0, 212,124,0, 212,124,126, 212,124,154, 212,124,204, 212,124,255,
	209,151,0, 209,151,0, 209,151,124, 209,151,152, 209,151,203, 209,151,255,
	200,200,0, 200,200,0, 200,200,118, 200,200,147, 200,200,200, 200,200,255,
	185,255,0, 185,255,0, 185,255,107, 185,255,139, 185,255,195, 185,255,255,
	255,0,0, 255,0,12, 255,0,128, 255,0,156, 255,0,206, 255,0,255,
	255,0,0, 255,0,7, 255,0,128, 255,0,155, 255,0,205, 255,0,255,
	255,119,0, 255,119,0, 255,119,124, 255,119,152, 255,119,203, 255,119,255,
	255,147,0, 255,147,0, 255,147,121, 255,147,150, 255,147,202, 255,147,255,
	255,197,0, 255,197,0, 255,197,115, 255,197,145, 255,197,199, 255,197,255,
	255,255,0, 255,255,0, 255,255,104, 255,255,137, 255,255,193, 255,255,255
};

ADOBE := array[] of {
	0,0,0, 0,0,36, 0,0,132, 0,0,157, 0,0,205, 0,0,255,
	0,35,0, 0,35,35, 0,35,131, 0,35,157, 0,35,205, 0,35,255,
	0,129,0, 0,129,23, 0,129,129, 0,129,155, 0,129,204, 0,129,255,
	0,154,0, 0,154,12, 0,154,128, 0,154,154, 0,154,203, 0,154,255,
	0,201,0, 0,201,0, 0,201,125, 0,201,152, 0,201,201, 0,201,255,
	0,255,0, 0,255,0, 0,255,120, 0,255,148, 0,255,199, 0,255,255,
	43,0,0, 43,0,36, 43,0,132, 43,0,157, 43,0,205, 43,0,255,
	35,35,0, 35,35,35, 35,35,131, 35,35,157, 35,35,205, 35,35,255,
	0,129,0, 0,129,23, 0,129,129, 0,129,155, 0,129,204, 0,129,255,
	0,154,0, 0,154,12, 0,154,128, 0,154,154, 0,154,203, 0,154,255,
	0,201,0, 0,201,0, 0,201,125, 0,201,152, 0,201,201, 0,201,255,
	0,255,0, 0,255,0, 0,255,120, 0,255,148, 0,255,199, 0,255,255,
	150,0,0, 150,0,36, 150,0,132, 150,0,157, 150,0,205, 150,0,255,
	149,35,0, 149,35,35, 149,35,131, 149,35,157, 149,35,205, 149,35,255,
	129,129,0, 129,129,23, 129,129,129, 129,129,155, 129,129,204, 129,129,255,
	117,154,0, 117,154,12, 117,154,128, 117,154,154, 117,154,203, 117,154,255,
	77,201,0, 77,201,0, 77,201,125, 77,201,152, 77,201,201, 77,201,255,
	0,255,0, 0,255,0, 0,255,120, 0,255,148, 0,255,199, 0,255,255,
	180,0,0, 180,0,36, 180,0,132, 180,0,157, 180,0,205, 180,0,255,
	178,35,0, 178,35,35, 178,35,131, 178,35,157, 178,35,205, 178,35,255,
	163,129,0, 163,129,23, 163,129,129, 163,129,155, 163,129,204, 163,129,255,
	154,154,0, 154,154,12, 154,154,128, 154,154,154, 154,154,203, 154,154,255,
	129,201,0, 129,201,0, 129,201,125, 129,201,152, 129,201,201, 129,201,255,
	67,255,0, 67,255,0, 67,255,120, 67,255,148, 67,255,199, 67,255,255,
	234,0,0, 234,0,36, 234,0,132, 234,0,157, 234,0,205, 234,0,255,
	233,35,0, 233,35,35, 233,35,131, 233,35,157, 233,35,205, 233,35,255,
	222,129,0, 222,129,23, 222,129,129, 222,129,155, 222,129,204, 222,129,255,
	216,154,0, 216,154,12, 216,154,128, 216,154,154, 216,154,203, 216,154,255,
	201,201,0, 201,201,0, 201,201,125, 201,201,152, 201,201,201, 201,201,255,
	174,255,0, 174,255,0, 174,255,120, 174,255,148, 174,255,199, 174,255,255,
	255,0,0, 255,0,36, 255,0,132, 255,0,157, 255,0,205, 255,0,255,
	255,35,0, 255,35,35, 255,35,131, 255,35,157, 255,35,205, 255,35,255,
	255,129,0, 255,129,23, 255,129,129, 255,129,155, 255,129,204, 255,129,255,
	255,154,0, 255,154,12, 255,154,128, 255,154,154, 255,154,203, 255,154,255,
	255,201,0, 255,201,0, 255,201,125, 255,201,152, 255,201,201, 255,201,255,
	255,255,0, 255,255,0, 255,255,120, 255,255,148, 255,255,199, 255,255,255
};

# iccinks.jpg's four inks, every colour of four levels of them
W := array[] of {0, 70, 160, 255};
INKS := array[] of {
	255,255,255, 214,214,214, 156,156,156, 31,28,28, 253,248,213, 212,207,178, 155,151,130, 30,27,22,
	252,240,155, 211,201,129, 154,146,93, 30,26,12, 250,232,13, 209,194,9, 153,141,4, 30,24,0,
	244,213,224, 204,178,187, 149,130,136, 29,22,23, 242,207,187, 203,173,156, 148,126,113, 28,21,17,
	241,200,135, 202,168,113, 147,122,81, 28,20,9, 239,194,10, 200,162,7, 146,117,3, 28,19,0,
	232,155,185, 194,129,154, 141,93,112, 27,12,17, 230,150,154, 193,125,128, 141,90,92, 26,12,12,
	229,145,111, 192,121,92, 140,87,65, 26,11,6, 227,140,6, 190,117,4, 139,84,2, 26,10,0,
	219,13,133, 183,9,110, 133,4,79, 25,0,9, 218,12,110, 182,8,91, 133,4,64, 24,0,6,
	216,11,78, 181,8,64, 132,4,44, 24,0,3, 215,10,3, 180,7,2, 131,3,1, 24,0,0,
	213,229,245, 178,191,205, 129,139,149, 24,24,26, 212,222,204, 177,186,171, 129,135,124, 23,23,20,
	210,215,148, 176,180,123, 128,131,89, 23,22,11, 209,208,12, 174,174,8, 127,126,4, 23,21,0,
	204,191,215, 170,160,180, 124,115,130, 22,18,22, 202,185,179, 169,155,150, 123,112,108, 22,17,16,
	201,179,130, 168,150,108, 122,108,77, 22,16,9, 200,173,9, 167,145,6, 121,104,3, 21,15,0,
	194,138,177, 162,115,148, 117,83,107, 20,10,16, 192,134,147, 161,111,123, 116,80,88, 20,9,11,
	191,130,106, 160,108,88, 116,77,62, 20,9,6, 190,125,6, 158,104,4, 115,74,2, 20,8,0,
	183,10,127, 153,7,105, 110,3,75, 19,0,8, 182,9,105, 152,6,87, 110,3,61, 18,0,5,
	180,9,74, 151,6,61, 109,3,42, 18,0,3, 179,8,3, 149,5,2, 108,3,1, 18,0,0,
	154,197,233, 128,164,195, 92,119,142, 14,19,25, 153,191,195, 128,159,163, 92,115,118, 14,18,19,
	152,185,141, 127,154,117, 91,112,84, 14,17,10, 151,179,11, 126,149,7, 90,108,4, 13,16,0,
	147,164,205, 123,137,171, 88,98,124, 13,14,20, 146,159,171, 122,133,143, 87,95,103, 13,13,15,
	145,154,123, 121,128,102, 87,92,73, 12,12,8, 144,149,8, 120,124,5, 86,89,3, 12,11,0,
	140,118,169, 116,98,141, 83,70,102, 12,7,15, 139,115,140, 115,95,117, 83,68,84, 11,7,10,
	138,111,101, 115,92,83, 82,65,59, 11,6,5, 137,107,5, 114,88,3, 81,63,3, 11,6,0,
	132,7,121, 109,5,100, 78,2,71, 10,0,7, 131,7,100, 109,4,82, 78,2,58, 10,0,5,
	130,6,71, 108,4,58, 77,2,40, 10,0,2, 129,6,3, 107,4,2, 76,2,1, 10,0,0,
	0,158,222, 0,132,186, 0,95,135, 0,13,23, 0,153,185, 0,128,155, 0,92,112, 0,12,17,
	1,148,134, 1,123,111, 0,89,80, 0,11,9, 0,143,10, 0,119,6, 0,85,3, 0,11,0,
	0,131,195, 0,109,163, 0,78,118, 0,9,19, 0,127,162, 0,106,135, 0,75,97, 0,8,14,
	1,123,117, 1,102,97, 0,73,69, 0,8,7, 0,119,7, 0,99,5, 0,70,3, 0,7,0,
	0,94,160, 0,77,133, 0,54,96, 0,4,13, 0,91,133, 0,75,111, 0,53,79, 0,4,9,
	0,88,95, 0,72,79, 0,51,56, 0,4,5, 0,85,5, 0,70,4, 0,49,2, 0,3,0,
	0,4,115, 0,3,95, 1,2,67, 0,0,7, 0,4,95, 0,3,78, 1,1,55, 0,0,4,
	0,4,67, 1,3,54, 1,1,37, 0,0,2, 0,4,2, 0,2,1, 0,1,1, 0,0,0,
};

file(t: ref T, name: string): array of byte
{
	fd := sys->open(DIR + name, Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("%s: %r", name));
	(nil, d) := sys->fstat(fd);
	b := array[int d.length] of byte;
	if(sys->readn(fd, b, len b) != len b)
		t.fatal(name + ": short");
	return b;
}

cube(): array of array of byte
{
	c := array[3] of {* => array[216] of byte};
	for(i := 0; i < 216; i++) {
		c[0][i] = byte V[i/36];
		c[1][i] = byte V[(i/6)%6];
		c[2][i] = byte V[i%6];
	}
	return c;
}

check(t: ref T, name: string, want: array of int)
{
	x := icc->tosrgb(icc->profile(file(t, name)));
	if(x == nil)
		t.fatal(name + ": no way to sRGB");
	c := cube();
	icc->apply(x, ref RImagefile->Rawimage(((0, 0), (216, 1)), nil, 0, byte 0, 3, c, RImagefile->CRGB, 0));
	worst := 0;
	for(i := 0; i < 216; i++)
		for(k := 0; k < 3; k++) {
			d := int c[k][i] - want[3*i + k];
			if(d < 0)
				d = -d;
			if(d > worst)
				worst = d;
		}
	t.assert(worst <= 1, sys->sprint("%s: %d levels off", name, worst));
	# a colour map the same
	m := array[3*216] of byte;
	c = cube();
	for(i = 0; i < 216; i++)
		(m[3*i], m[3*i+1], m[3*i+2]) = (c[0][i], c[1][i], c[2][i]);
	icc->apply(x, ref RImagefile->Rawimage(((0, 0), (1, 1)), m, 0, byte 0, 1, nil, RImagefile->CRGB1, 0));
	worst = 0;
	for(i = 0; i < len m; i++)
		if(int m[i] - want[i] > 1 || want[i] - int m[i] > 1)
			worst++;
	t.asserteq(worst, 0, name + ": a colour map");
}

testP3(t: ref T)
{
	check(t, "iccp3.png", P3);
	check(t, "iccp3.webp", P3);
}

# a press's four inks, by its profile's table; what a JPEG has is 255
# less each
testInks(t: ref T)
{
	x := icc->inks(icc->profile(file(t, "iccinks.jpg")));
	if(x == nil)
		t.fatal("iccinks.jpg: no way to sRGB");
	t.assert(icc->inks(icc->profile(file(t, "iccp3.png"))) == nil, "a profile of light is not of inks");
	c := array[4] of {* => array[256] of byte};
	for(i := 0; i < 256; i++)
		for(k := 0; k < 4; k++)
			c[k][i] = byte (255 - W[(i >> (6 - 2*k)) & 3]);
	icc->inkrgb(x, c[0], c[1], c[2], c[3]);
	worst := 0;
	for(i = 0; i < 256; i++)
		for(j := 0; j < 3; j++) {
			off := int c[j][i] - INKS[3*i + j];
			if(off < 0)
				off = -off;
			if(off > worst)
				worst = off;
		}
	t.assert(worst <= 3, sys->sprint("inks: %d levels off", worst));
	# a table that says it is longer than it is
	d := icc->profile(file(t, "iccinks.jpg"));
	for(i = 132; i < 200; i++) {
		b := array[len d] of byte;
		b[0:] = d;
		b[i] = byte 255;
		icc->inks(b);
		icc->inks(d[0:i]);
	}
}

# a PNG's cICP chunk: Display P3's code points give what its profile
# does, sRGB's nothing, over a profile there is
testCicp(t: ref T)
{
	p3 := icc->ofimage(cicppng(t, 12, 13));
	if(p3 == nil)
		t.fatal("Display P3: no way to sRGB");
	c := cube();
	icc->apply(p3, ref RImagefile->Rawimage(((0, 0), (216, 1)), nil, 0, byte 0, 3, c, RImagefile->CRGB, 0));
	worst := 0;
	for(i := 0; i < 216; i++)
		for(k := 0; k < 3; k++) {
			d := int c[k][i] - P3[3*i + k];
			if(d < 0)
				d = -d;
			if(d > worst)
				worst = d;
		}
	t.assert(worst <= 2, sys->sprint("Display P3: %d levels off", worst));
	t.assert(icc->ofimage(cicppng(t, 1, 13)) == nil, "sRGB's: nothing to do");
	t.assert(icc->ofimage(cicppng(t, 200, 13)) == nil, "primaries there are none of");
	t.assert(icc->ofimage(cicppng(t, 9, 16)) != nil, "BT.2020 with PQ");
	t.assert(icc->ofimage(file(t, "iccp3.png")) != nil, "a profile, for want of one");
}

# iccp3.png with a cICP chunk after its header, its profile kept
cicppng(t: ref T, prim, trans: int): array of byte
{
	d := file(t, "iccp3.png");
	a := array[len d + 16] of {* => byte 0};
	a[0:] = d[0:33];
	a[33:] = array[] of {byte 0, byte 0, byte 0, byte 4, byte 'c', byte 'I', byte 'C', byte 'P', byte prim, byte trans, byte 0, byte 1};
	a[49:] = d[33:];
	return a;
}

testAdobe(t: ref T)
{
	check(t, "iccadobe.jpg", ADOBE);
}

testNone(t: ref T)
{
	p := icc->profile(file(t, "iccsrgb.png"));
	t.assert(p != nil, "an sRGB profile read");
	t.assert(icc->tosrgb(p) == nil, "and nothing to do");
	t.assert(icc->profile(file(t, "rb.png")) == nil, "a PNG with none");
	t.assert(icc->profile(file(t, "rb.jpg")) == nil, "a JPEG with none");
	t.assert(icc->profile(file(t, "rb.webp")) == nil, "a WebP with none");
	t.assert(icc->tosrgb(nil) == nil, "no profile");
}

# a grey picture's one plane given as all three
testShared(t: ref T)
{
	x := icc->tosrgb(icc->profile(file(t, "iccp3.png")));
	y := array[] of {byte 0, byte 128, byte 255};
	c := array[] of {y, y, y};
	icc->apply(x, ref RImagefile->Rawimage(((0, 0), (3, 1)), nil, 0, byte 0, 3, c, RImagefile->CRGB, 0));
	for(i := 0; i < 3; i++)
		for(k := 0; k < 3; k++) {
			d := int c[k][i] - (array[] of {0, 128, 255})[i];
			t.assert(d >= -1 && d <= 1, "grey stays grey");
		}
}

# files and profiles changed, cut and grown: an answer or none, and no
# exception
testHostile(t: ref T)
{
	seed := 12345;
	names := array[] of {"iccp3.png", "iccadobe.jpg", "iccp3.webp"};
	bad := 0;
	for(n := 0; n < len names; n++) {
		f := file(t, names[n]);
		p := icc->profile(f);
		for(i := 0; i < 1500; i++) {
			src := f;
			if(i & 1)
				src = p;
			b := array[len src] of byte;
			b[0:] = src;
			for(k := 0; k < 1 + i%4; k++) {
				seed = seed * 1103515245 + 12345;
				at := (seed >> 8) & 16r7fffff;
				# (an even one: the headers' lengths and counts)
				if(k & 1)
					at %= len b;
				else
					at %= 256;
				if(at < len b)
					b[at] = byte (seed >> 16);
			}
			if(i%5 == 0)
				b = b[0:((seed >> 8) & 16r7fffff) % (len b + 1)];
			{
				if(src == f)
					b = icc->profile(b);
				x := icc->tosrgb(b);
				if(x != nil)
					icc->apply(x, ref RImagefile->Rawimage(((0, 0), (216, 1)), nil, 0, byte 0, 3, cube(), RImagefile->CRGB, 0));
			} exception e {
			"*" =>
				if(bad++ < 3)
					t.log(sys->sprint("%s, %d: %s", names[n], i, e));
			}
		}
	}
	t.asserteq(bad, 0, "no exception");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil)
		raise "fail:cannot load testing";
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	icc = load Icc Icc->PATH;
	if(icc == nil)
		raise "fail:cannot load icc";
	run("DisplayP3", testP3);
	run("Cicp", testCicp);
	run("Inks", testInks);
	run("AdobeRGB", testAdobe);
	run("None", testNone);
	run("Shared", testShared);
	run("Hostile", testHostile);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
