/*
 * Text measured and drawn in a font with no glyph for some of it and
 * nothing to show in its place, the runes ending where the memory does
 * (tests/host/libdraw_noglyph_test.sh).
 */
#include "lib9.h"
#include "draw.h"
#include <sys/mman.h>
#include <unistd.h>

enum { Glyph = 7 };	/* how wide the characters the font has are */

static int failed;
static Font font;
static Rune *end;	/* the first rune past memory that can be read */

/* what the text code calls to load a glyph or draw one: nothing here has any */
static void
unwanted(char *fn)
{
	print("FAIL: %s called, with no display\n", fn);
	_exit(1);
}
uchar*	bufimage(Display *d, int n) { USED(d); USED(n); unwanted("bufimage"); return nil; }
uchar*	_bufimageop(Display *d, int n, Drawop op) { USED(d); USED(n); USED(op); unwanted("_bufimageop"); return nil; }
int	flushimage(Display *d, int v) { USED(d); USED(v); unwanted("flushimage"); return -1; }
Image*	allocimage(Display *d, Rectangle r, ulong c, int repl, ulong v) { USED(d); USED(r.min.x); USED(c); USED(repl); USED(v); unwanted("allocimage"); return nil; }
int	freeimage(Image *i) { USED(i); unwanted("freeimage"); return -1; }
void	freesubfont(Subfont *s) { USED(s); unwanted("freesubfont"); }
Subfont*	lookupsubfont(Display *d, char *n) { USED(d); USED(n); unwanted("lookupsubfont"); return nil; }
Subfont*	_getsubfont(Display *d, char *n) { USED(d); USED(n); unwanted("_getsubfont"); return nil; }
char*	subfontname(char *c, char *f, int d) { USED(c); USED(f); USED(d); unwanted("subfontname"); return nil; }
int	_drawprint(int fd, char *fmt, ...) { USED(fd); USED(fmt); return 0; }

static void
check(char *what, int got, int want)
{
	if(got == want)
		print("PASS: %s\n", what);
	else{
		print("FAIL: %s: got %d, want %d\n", what, got, want);
		failed = 1;
	}
}

/* a font with no subfonts has what is in its cache and no other character */
static void
fontwith(char *has)
{
	int i;
	Cacheinfo *c;

	free(font.cache);
	memset(&font, 0, sizeof font);
	font.name = "noglyph";
	font.height = 10;
	font.ascent = 8;
	font.ncache = NFCACHE+NFLOOK;
	font.cache = calloc(font.ncache, sizeof font.cache[0]);
	font.age = 1;
	for(; *has; has++){
		c = &font.cache[(17 * (uint)*has) & (font.ncache-NFLOOK-1)];
		for(i = 0; i < NFLOOK && c->age; i++)
			c++;
		c->value = *has;
		c->width = Glyph;
		c->age = 1;
	}
}

/* n runes, the last of them the last that can be read */
static Rune*
atend(char *s, int n)
{
	int i;
	Rune *r;

	r = end - n;
	for(i = 0; i < n; i++)
		r[i] = s[i % strlen(s)];
	return r;
}

int
main(void)
{
	long pg;
	char *m;
	Image dst;
	Point p;

	pg = sysconf(_SC_PAGESIZE);
	m = mmap(nil, 2*pg, PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANON, -1, 0);
	if(m == MAP_FAILED || mprotect(m+pg, pg, PROT_NONE) < 0){
		print("FAIL: cannot make a guard page: %r\n");
		return 1;
	}
	end = (Rune*)(m + pg);

	fontwith("");
	check("one rune, no glyph", runestringnwidth(&font, atend("x", 1), 1), 0);
	check("300 runes, no glyph", runestringnwidth(&font, atend("x", 300), 300), 0);

	fontwith("ab");
	check("a glyph, then none", runestringnwidth(&font, atend("ax", 2), 2), Glyph);
	check("none, then a glyph", runestringnwidth(&font, atend("xa", 2), 2), Glyph);
	check("300 runes, every other one with a glyph",
		runestringnwidth(&font, atend("xa", 300), 300), 150*Glyph);
	check("100 with none among 200", runestringnwidth(&font, atend("axxb", 200), 200), 100*Glyph);
	/* a length ends the text, and what follows it is not measured */
	check("the length counts a rune with no glyph", runestringnwidth(&font, atend("xaaa", 4), 2), Glyph);
	check("and a character of a string", stringnwidth(&font, "xaaa", 2), Glyph);
	check("one of several bytes", stringnwidth(&font, "\xe2\x80\xa2""aaa", 2), Glyph);
	check("a string measured whole", stringwidth(&font, "axbxa"), 3*Glyph);
	check("a string with no glyph at all", stringwidth(&font, "xyz"), 0);
	check("no length", runestringnwidth(&font, end, 0), 0);

	/* drawn: with no glyph nothing is sent to a display, so none is needed */
	fontwith("");
	memset(&dst, 0, sizeof dst);
	p = runestringn(&dst, Pt(3, 4), &dst, ZP, &font, atend("x", 1), 1);
	check("one rune with no glyph drawn", p.x, 3);
	p = runestringn(&dst, Pt(3, 4), &dst, ZP, &font, atend("x", 300), 300);
	check("300 of them drawn", p.x, 3);
	p = runestringn(&dst, Pt(3, 4), &dst, ZP, &font, end, 0);
	check("no length drawn", p.x, 3);
	return failed;
}
