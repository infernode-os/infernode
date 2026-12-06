#include "lib9.h"
#include "draw.h"

Subfont*
getdefont(Display *d)
{
	char *hdr, *p;
	int n;
	Fontchar *fc;
	Subfont *f;
	int ld;
	Rectangle r;
	Image *i;
	char *copy, *end;

	/*
	 * The data word-aligned: true with Plan 9 compilers but not in
	 * general (the riscv64 kernel's is 2 bytes off).  It is copied to a
	 * buffer of its own when it is not.  It used to be moved within
	 * defontdata itself, which held only for the first call: every
	 * display after that read the bytes moved again, a header of
	 * garbage, and got no default font (the second display of a
	 * board's boot, wm/logon's when wm/osk's came first: "'*default*'
	 * file does not exist").  The byte order is right because the
	 * data is declared as char*, not ulong*.
	 */
	copy = nil;
	p = (char*)defontdata;
	if(((ulong)p & 3) != 0){
		copy = malloc(sizeofdefont);
		if(copy == nil)
			return 0;
		memmove(copy, p, sizeofdefont);
		p = copy;
	}
	end = p + sizeofdefont;
	ld = atoi(p+0*12);
	r.min.x = atoi(p+1*12);
	r.min.y = atoi(p+2*12);
	r.max.x = atoi(p+3*12);
	r.max.y = atoi(p+4*12);

	f = nil;
	i = allocimage(d, r, drawld2chan[ld], 0, 0);
	if(i == 0)
		goto Out;

	p += 5*12;
	n = loadimage(i, r, (uchar*)p, end-p);
	if(n < 0){
		freeimage(i);
		goto Out;
	}

	hdr = p+n;
	n = atoi(hdr);
	p = hdr+3*12;
	fc = malloc(sizeof(Fontchar)*(n+1));
	if(fc == 0){
		freeimage(i);
		goto Out;
	}
	_unpackinfo(fc, (uchar*)p, n);
	f = allocsubfont("*default*", n, atoi(hdr+12), atoi(hdr+24), fc, i);
	if(f == 0){
		freeimage(i);
		free(fc);
	}
Out:
	free(copy);
	return f;
}
