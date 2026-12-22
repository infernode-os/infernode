#include "lib9.h"
#include "kernel.h"
#include "draw.h"
#include "tk.h"

#define RGB(R,G,B) (((ulong)(R)<<24)|((G)<<16)|((B)<<8)|(0xff))
#define HEXRGB(v)	RGB(((v)>>16)&0xff, ((v)>>8)&0xff, (v)&0xff)

/*
 * Default Tk colour palette.
 *
 * The palette is sourced from the *active lucitheme* — the same flat
 * key/value files lucitheme reads (/lib/lucifer/theme/current names the
 * theme; /lib/lucifer/theme/<name> holds its colours).  This is what
 * lets the whole Tk toolkit follow the selected theme: Brimstone (dark)
 * or Halo (light) or any user theme, with no per-widget colour options.
 * Every Tk widget inherits these through its TkEnv unless an app
 * overrides a specific colour.
 *
 * If the theme files cannot be read (absent namespace, custom embeddings
 * of the toolkit), the built-in Brimstone constants below are the
 * fallback, and any individual key missing from a theme file falls back
 * to its Brimstone value too.
 *
 * Independent of *which* theme is active, the look is flat 2D: the
 * light/dark relief shades are pinned to the one border colour instead
 * of computed highlights, so a raised/sunken widget renders as a uniform
 * hard frame, never a bevel.  That structure lives here; only the source
 * colours change per theme.
 */
/*
 * The keys the toolkit reads, and Brimstone's value for each (the
 * fallback when there is no theme, or a theme does not set one).  The
 * interaction roles (menuhilittext to windowborderdim) a theme does not
 * set are made from others, as lucitheme.b's derive() makes them, so a
 * theme written before they existed looks as it did, with the text on
 * each ground made to read.
 */
enum
{
	PBg, PBorder, PMenuhilit, PText, PAccent, PDim, PWinborder,
	PMenubg, PMenuborder, PMenutext, PMenudim, PMenuhilittext,
	PHover, PHovertext, PPress, PPresstext, PSelbg, PSeltext,
	PWinborderdim, PCursor, PScroll, PThumb,
	NPAL,
	PTransparent = -2,	/* special: DTransparent, not a theme colour */
	Unset = ~0
};

typedef struct Palette Palette;
struct Palette
{
	ulong	v[NPAL];	/* 0xRRGGBB per field, or Unset */
};

typedef struct Coltab Coltab;
struct Coltab {
	int	c;	/* TkC* palette slot                          */
	int	f;	/* palette field index, or PTransparent       */
};

static char *palkey[NPAL] = {
	"bg",
	"border",
	"menuhilit",
	"text",
	"accent",
	"dim",
	"windowborder",
	"menubg",
	"menuborder",
	"menutext",
	"menudim",
	"menuhilittext",
	"hover",
	"hovertext",
	"press",
	"presstext",
	"selbg",
	"seltext",
	"windowborderdim",
	"cursor",
	"editscroll",
	"editthumb",
};

static ulong paldflt[NPAL] = {
	0x080808,	/* bg */
	0x242424,	/* border */
	0x1E1E1E,	/* menuhilit */
	0xCCCCCC,	/* text */
	0xE8553A,	/* accent */
	0x858585,	/* dim */
	0x1A1A1A,	/* windowborder */
	0x0D0D0D,	/* menubg */
	0x2A2A2A,	/* menuborder */
	0xCCCCCC,	/* menutext */
	0x666666,	/* menudim */
	0xCCCCCC,	/* menuhilittext */
	0x1E1E1E,	/* hover */
	0xCCCCCC,	/* hovertext */
	0x2E2E2E,	/* press */
	0xEEEEEE,	/* presstext */
	0xE8553A,	/* selbg */
	0x080808,	/* seltext */
	0x1A1A1A,	/* windowborderdim */
	0xE8553A,	/* cursor */
	0x1A1A1A,	/* editscroll */
	0x666666,	/* editthumb */
};

/*
 * Every widget's colours.  Flat 2D: the light and dark relief shades
 * are the border colour, never a bevel.
 */
static Coltab coltab[] =
{
	TkCbackgnd,		PBg,
	TkCbackgndlght,		PBorder,
	TkCbackgnddark,		PBorder,
	TkCactivebgnd,		PHover,		/* under the pointer */
	TkCactivebgndlght,	PBorder,
	TkCactivebgnddark,	PBorder,
	TkCactivefgnd,		PHovertext,
	TkCforegnd,		PText,
	TkCselect,		PAccent,	/* check/radio indicator */
	TkCselectbgnd,		PSelbg,		/* selected text, a toggle on */
	TkCselectbgndlght,	PSelbg,
	TkCselectbgnddark,	PSelbg,
	TkCselectfgnd,		PSeltext,
	TkCdisablefgnd,		PDim,
	TkChighlightfgnd,	PAccent,	/* keyboard-focus highlight */
	TkCtransparent,		PTransparent,
	TkCwinborder,		PWinborder,	/* relief solid: window frames */
	TkCwinborderdim,	PWinborderdim,
	TkCpressbgnd,		PPress,		/* a button held down */
	TkCpressfgnd,		PPresstext,
	TkCcursor,		PCursor,	/* the insertion caret */
	TkCscroll,		PScroll,	/* scroll bars, as an editor's */
	TkCthumb,		PThumb,
	-1,	0,
};

/*
 * A menu's (TkEnv.menu), over the above: the theme's menu colours,
 * and the item under the pointer as the theme's menus show it.
 */
static Coltab menutab[] =
{
	TkCbackgnd,		PMenubg,
	TkCbackgndlght,		PMenuborder,
	TkCbackgnddark,		PMenuborder,
	TkCforegnd,		PMenutext,
	TkCactivebgnd,		PMenuhilit,
	TkCactivebgndlght,	PMenuborder,
	TkCactivebgnddark,	PMenuborder,
	TkCactivefgnd,		PMenuhilittext,
	TkCpressbgnd,		PMenuhilit,
	TkCpressfgnd,		PMenuhilittext,
	TkCdisablefgnd,		PMenudim,
	-1,	0,
};

/* sRGB to linear light, times 10^6, by the 8-bit value */
static int lin[256] = {
	0, 304, 607, 911, 1214, 1518, 1821, 2125,
	2428, 2732, 3035, 3347, 3677, 4025, 4391, 4777,
	5182, 5605, 6049, 6512, 6995, 7499, 8023, 8568,
	9134, 9721, 10330, 10960, 11612, 12286, 12983, 13702,
	14444, 15209, 15996, 16807, 17642, 18500, 19382, 20289,
	21219, 22174, 23153, 24158, 25187, 26241, 27321, 28426,
	29557, 30713, 31896, 33105, 34340, 35601, 36889, 38204,
	39546, 40915, 42311, 43735, 45186, 46665, 48172, 49707,
	51269, 52861, 54480, 56128, 57805, 59511, 61246, 63010,
	64803, 66626, 68478, 70360, 72272, 74214, 76185, 78187,
	80220, 82283, 84376, 86500, 88656, 90842, 93059, 95307,
	97587, 99899, 102242, 104616, 107023, 109462, 111932, 114435,
	116971, 119538, 122139, 124772, 127438, 130136, 132868, 135633,
	138432, 141263, 144128, 147027, 149960, 152926, 155926, 158961,
	162029, 165132, 168269, 171441, 174647, 177888, 181164, 184475,
	187821, 191202, 194618, 198069, 201556, 205079, 208637, 212231,
	215861, 219526, 223228, 226966, 230740, 234551, 238398, 242281,
	246201, 250158, 254152, 258183, 262251, 266356, 270498, 274677,
	278894, 283149, 287441, 291771, 296138, 300544, 304987, 309469,
	313989, 318547, 323143, 327778, 332452, 337164, 341914, 346704,
	351533, 356400, 361307, 366253, 371238, 376262, 381326, 386429,
	391572, 396755, 401978, 407240, 412543, 417885, 423268, 428690,
	434154, 439657, 445201, 450786, 456411, 462077, 467784, 473531,
	479320, 485150, 491021, 496933, 502886, 508881, 514918, 520996,
	527115, 533276, 539479, 545724, 552011, 558340, 564712, 571125,
	577580, 584078, 590619, 597202, 603827, 610496, 617207, 623960,
	630757, 637597, 644480, 651406, 658375, 665387, 672443, 679542,
	686685, 693872, 701102, 708376, 715694, 723055, 730461, 737910,
	745404, 752942, 760525, 768151, 775822, 783538, 791298, 799103,
	806952, 814847, 822786, 830770, 838799, 846873, 854993, 863157,
	871367, 879622, 887923, 896269, 904661, 913099, 921582, 930111,
	938686, 947307, 955973, 964686, 973445, 982251, 991102, 1000000
};

/* relative luminance (WCAG 2), times 10^6 */
static int
luminance(ulong c)
{
	/* the sum passes an int */
	return ((vlong)2126*lin[(c>>16)&0xFF] + (vlong)7152*lin[(c>>8)&0xFF] + (vlong)722*lin[c&0xFF]) / 10000;
}

/* WCAG 2 contrast, times 100 */
static int
contrast(ulong a, ulong b)
{
	int la, lb, t;

	la = luminance(a) + 50000;
	lb = luminance(b) + 50000;
	if(la < lb){
		t = la;
		la = lb;
		lb = t;
	}
	return 100*la / lb;
}

/* fg if it reads on bg (4.5:1), else black or white: lucitheme's readable */
static ulong
readable(ulong fg, ulong bg)
{
	if(contrast(fg, bg) >= 450)
		return fg;
	if(contrast(0x000000, bg) >= contrast(0xFFFFFF, bg))
		return 0x000000;
	return 0xFFFFFF;
}

/* the keys a theme left Unset, as lucitheme.b's derive() makes them */
static void
derive(Palette *pal)
{
	ulong *v;

	v = pal->v;
	if(v[PMenuhilittext] == Unset)
		v[PMenuhilittext] = readable(v[PMenutext], v[PMenuhilit]);
	if(v[PHover] == Unset)
		v[PHover] = v[PMenuhilit];
	if(v[PHovertext] == Unset)
		v[PHovertext] = readable(v[PText], v[PHover]);
	if(v[PPress] == Unset)
		v[PPress] = v[PHover];
	if(v[PPresstext] == Unset)
		v[PPresstext] = readable(v[PHovertext], v[PPress]);
	if(v[PSelbg] == Unset)
		v[PSelbg] = v[PAccent];
	if(v[PSeltext] == Unset)
		v[PSeltext] = readable(v[PBg], v[PSelbg]);
	if(v[PWinborderdim] == Unset)
		v[PWinborderdim] = v[PWinborder];
}

/*
 * Read a small namespace file whole into buf (NUL-terminated).  Returns
 * the byte count, or -1 if it could not be read.  Uses the same
 * namespace-aware primitives the font loader uses one call earlier in
 * tknewenv, so it is safe in this context.
 */
enum { Maxtheme = 64*1024 };

static int
readsmall(char *name, char *buf, int nbuf)
{
	int fd, n;

	fd = libopen(name, OREAD);
	if(fd < 0)
		return -1;
	n = libreadn(fd, buf, nbuf-1);
	libclose(fd);
	if(n < 0)
		return -1;
	buf[n] = 0;
	return n;
}

static int
hexbyte(char *p)
{
	int hi, lo;

	hi = *p++;
	if(hi >= '0' && hi <= '9') hi -= '0';
	else if(hi >= 'a' && hi <= 'f') hi -= 'a'-10;
	else if(hi >= 'A' && hi <= 'F') hi -= 'A'-10;
	else return -1;
	lo = *p;
	if(lo >= '0' && lo <= '9') lo -= '0';
	else if(lo >= 'a' && lo <= 'f') lo -= 'a'-10;
	else if(lo >= 'A' && lo <= 'F') lo -= 'A'-10;
	else return -1;
	return (hi<<4)|lo;
}

/*
 * Parse "key RRGGBB" lines from a lucitheme file.  For each palette field
 * whose key is present, overwrite pal->v[field].  Lines beginning with
 * '#', blank lines, and unrecognised keys are ignored.
 */
static void
parsetheme(char *buf, Palette *pal)
{
	char *p, *e, *k, *v;
	int i, r, g, b;

	p = buf;
	while(*p) {
		/* isolate the line [p, e) */
		e = p;
		while(*e && *e != '\n')
			e++;
		/* skip leading space */
		k = p;
		while(k < e && (*k == ' ' || *k == '\t'))
			k++;
		if(k < e && *k != '#') {
			/* key token */
			v = k;
			while(v < e && *v != ' ' && *v != '\t')
				v++;
			/* split key/value */
			if(v < e) {
				char *ke = v;
				while(v < e && (*v == ' ' || *v == '\t'))
					v++;
				if(v + 6 <= e) {
					r = hexbyte(v);
					g = hexbyte(v+2);
					b = hexbyte(v+4);
					if(r >= 0 && g >= 0 && b >= 0) {
						int klen = ke - k;
						for(i = 0; i < NPAL; i++) {
							if(strlen(palkey[i]) == klen
							&& strncmp(k, palkey[i], klen) == 0) {
								pal->v[i] = ((ulong)r<<16)|(g<<8)|b;
								break;
							}
						}
					}
				}
			}
		}
		if(*e == 0)
			break;
		p = e + 1;
	}
}

/*
 * Resolve the active palette.  Cached on the contents of
 * /lib/lucifer/theme/current so the common case (many envs, one theme)
 * costs one tiny read; a theme switch (current changes) triggers a
 * reparse, so live switching keeps working for toplevels created after.
 */
static void
loadpalette(Palette *pal)
{
	static char cached[64];		/* last theme name parsed        */
	static Palette cachepal;
	static int haveinit;
	char cur[64], path[128], *buf;
	int n, i;

	if(readsmall("/lib/lucifer/theme/current", cur, sizeof cur) < 0)
		cur[0] = 0;
	/* trim trailing whitespace/newline from the name */
	for(n = strlen(cur); n > 0; n--) {
		int c = cur[n-1];
		if(c == '\n' || c == '\r' || c == ' ' || c == '\t')
			cur[n-1] = 0;
		else
			break;
	}

	if(haveinit && strcmp(cur, cached) == 0) {
		*pal = cachepal;
		return;
	}

	/* start from Brimstone fallbacks, then overlay the theme file */
	for(i = 0; i < NPAL; i++)
		pal->v[i] = paldflt[i];

	if(cur[0]) {
		/* the roles a theme may leave to derive(): not Brimstone's */
		for(i = PMenuhilittext; i <= PWinborderdim; i++)
			pal->v[i] = Unset;
		snprint(path, sizeof path, "/lib/lucifer/theme/%s", cur);
		/* the whole file: a theme with comments passes 4K */
		buf = malloc(Maxtheme);
		if(buf != nil && readsmall(path, buf, Maxtheme) >= 0)
			parsetheme(buf, pal);
		free(buf);
	}

	derive(pal);

	strncpy(cached, cur, sizeof cached - 1);
	cached[sizeof cached - 1] = 0;
	cachepal = *pal;
	haveinit = 1;
}

static void setcolours(TkEnv*, Coltab*, Palette*);

void
tksetenvcolours(TkEnv *env)
{
	Palette pal;

	loadpalette(&pal);

	setcolours(env, coltab, &pal);
	if(env->menu)
		setcolours(env, menutab, &pal);
}

static void
setcolours(TkEnv *env, Coltab *c, Palette *pal)
{
	ulong rgba;

	for(; c->c != -1; c++) {
		if(env->own & (1<<c->c))
			continue;
		if(c->f == PTransparent)
			rgba = DTransparent;
		else
			rgba = HEXRGB(pal->v[c->f]);
		env->colors[c->c] = tkrgbashade(rgba, TkSameshade);
		env->set |= (1<<c->c);
	}
}

/*
 * A menu's environment: a copy of env with the theme's menu colours
 * (those an option gave env are kept).  A retheme gives them again
 * (tksetenvcolours, env->menu).
 */
TkEnv*
tkmenuenv(TkEnv *env)
{
	TkEnv *ne;

	if(env->menu){
		env->ref++;
		return env;
	}
	/* held twice, tkdupenv makes a copy and gives the second back */
	env->ref++;
	ne = env;
	if(tkdupenv(&ne) == nil){
		env->ref--;
		return nil;
	}
	ne->menu = 1;
	tksetenvcolours(ne);
	return ne;
}
