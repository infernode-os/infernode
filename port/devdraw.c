/*
 * The draw device, #i: /dev/draw and /dev/screen.
 *
 * One source for both kernels.  The emulator (emu/port/devdraw.c) and
 * the native kernel (os/port/devdraw.c) each compile it through a short
 * wrapper that includes that kernel's headers and defines what differs
 * between them:
 *
 *	drawsleep, drawwakeup	the kernel's sleep and wakeup
 *	swcursorhide, swcursorshow
 *				take a software cursor off the screen and
 *				put it back (no-ops where the cursor is not
 *				drawn into the frame buffer)
 *	COLORMAP		defined where the screen has a colour map to
 *				read and write, with setcolor, getcolor and
 *				drawactive
 *	drawdevtab		the device table, whose shape is the kernel's
 *
 * Nothing here includes a kernel header, so the wrapper's are the only
 * ones in force.
 */

enum
{
	Qtopdir		= 0,
	Qnew,
	Q3rd,
	Q2nd,
	/*
	 * Qscreen sits BEFORE Qcolormap deliberately. The test for "this
	 * file belongs to no client" throughout this file is
	 * QID(c->qid) < Qcolormap, and /dev/screen belongs to no client:
	 * it is the whole display, readable by anyone, not a per-client
	 * image.
	 */
	Qscreen,
	Qcolormap,
	Qctl,
	Qdata,
	Qrefresh,
};

/*
 * Qid path is:
 *	 4 bits of file type (qids above)
 *	24 bits of mux slot number +1; 0 means not attached to client
 */
#define	QSHIFT	4	/* location in qid of client # */

#define	QID(q)		((((ulong)(q).path)&0x0000000F)>>0)
#define	CLIENTPATH(q)	((((ulong)q)&0x7FFFFFF0)>>QSHIFT)
#define	CLIENT(q)	CLIENTPATH((q).path)

#define	NHASH		(1<<5)
#define	Maxpath		(1<<20)	/* bytes of path one client may send for one fill or stroke */
#define	HASHMASK	(NHASH-1)
#define	IOUNIT	(64*1024)

typedef struct Client Client;
typedef struct Draw Draw;
typedef struct DImage DImage;
typedef struct DScreen DScreen;
typedef struct CScreen CScreen;
typedef struct FChar FChar;
typedef struct Refresh Refresh;
typedef struct Refx Refx;
typedef struct DName DName;
typedef struct Scope Scope;

ulong blanktime = 30;	/* in minutes; a half hour */

struct Draw
{
	/*
	 * Named, not anonymous.
	 *
	 * This tree de-anonymises Plan 9 C by hand rather than compiling
	 * with -fms-extensions: that flag only downgrades the
	 * container-passing to a warning WITHOUT performing the
	 * conversion, which is correct only when the member sits at
	 * offset 0. Tested at offset 16 it wrote to offset 0, clobbering
	 * an unrelated field and leaving the lock untouched -- silent
	 * corruption on every acquisition.
	 */
	QLock	l;
	int		clientid;
	int		nclient;
	Client**	client;
	int		nname;
	DName*	name;
	int		vers;
	Scope*	scopes;		/* attach specs seen, each a scope (below) */
	int		nscope;
	ulong		scopeid;	/* the last scope's id; ids are never used again */
	int		softscreen;
	int		blanked;	/* screen turned off */
	ulong		blanktime;	/* time of last operation */
	ulong		savemap[3*256];
};

struct Client
{
	Ref		r;
	DImage*		dimage[NHASH];
	CScreen*	cscreen;
	Refresh*	refresh;
	Rendez		refrend;
	uchar*		readdata;
	int		nreaddata;
	int		busy;
	int		clientid;
	int		slot;
	int		refreshme;
	int		infoid;
	int		op;
	uchar*		path;	/* a path arriving in pieces ('U'), for the next 'G' or 'g' */
	int		npath;
	ulong		scope;	/* the scope it was made in; 0, none */
};

struct Refresh
{
	DImage*		dimage;
	Rectangle	r;
	Refresh*	next;
};

struct Refx
{
	Client*		client;
	DImage*		dimage;
};

struct DName
{
	char			*name;
	Client	*client;
	DImage*		dimage;
	int			vers;
	ulong		scope;	/* the scope it was given in; 0, none */
};

/*
 * A scope: what a client attached as #i<spec>, spec not empty, sees of
 * the draw device (draw(3)), so that a program served the device from
 * elsewhere -- rcpu(1)'s far end -- reaches only its own:
 *  - the top directory has draw and not screen;
 *  - draw lists and opens only the scope's clients;
 *  - a client's image 0 is a 1x1 image of its own, not the screen;
 *  - names it gives are the scope's, and it finds only the scope's,
 *    and unscoped names beginning "<spec>.", which is how what made
 *    the scope gives it a window;
 *  - it attaches only the scope's public screens, and does not change
 *    the colour map or the debugging flag;
 *  - it moves, raises and lowers ('o', 't') only windows on screens
 *    made in the scope: the window given it stays where, and under
 *    what, the machine put it.
 * Unscoped clients see only unscoped names; nothing else changes for
 * them.  A channel carries its scope's id in its dev; ids are never
 * used again, so a channel of a scope that is gone reaches nothing.
 */
enum {
	Maxscope	= 4096,	/* scopes made while the system runs */
};

struct Scope
{
	ulong	id;
	char*	name;
	Scope*	next;
};

struct FChar
{
	int		minx;	/* left edge of bits */
	int		maxx;	/* right edge of bits */
	uchar		miny;	/* first non-zero scan-line */
	uchar		maxy;	/* last non-zero scan-line + 1 */
	schar		left;	/* offset of baseline */
	uchar		width;	/* width of baseline */
};

/*
 * Reference counts in DImages:
 *	one per open by original client
 *	one per screen image or fill
 * 	one per image derived from this one by name
 */
struct DImage
{
	int		id;
	int		ref;
	char		*name;
	int		vers;
	Memimage*	image;
	int		ascent;
	int		nfchar;
	FChar*		fchar;
	DScreen*	dscreen;	/* 0 if not a window */
	DImage*	fromname;	/* image this one is derived from, by name */
	ulong		nscope;	/* the scope of the name it came by */
	DImage*		next;
};

struct CScreen
{
	DScreen*	dscreen;
	CScreen*	next;
};

struct DScreen
{
	int		id;
	int		public;
	int		ref;
	DImage	*dimage;
	DImage	*dfill;
	Memscreen*	screen;
	Client*		owner;
	ulong		scope;	/* the owner's scope, which may attach it if public */
	DScreen*	next;
};

static	Draw		sdraw;
	Memimage	*screenimage;	/* read by some emulator window code */
static	Memdata	screendata;
static	Rectangle	flushrect;
static	int		waste;
static	DScreen*	dscreen;
extern	void		flushmemscreen(Rectangle);
	void		drawmesg(Client*, void*, int);
	void		drawuninstall(Client*, int);
	void		drawfreedimage(DImage*);
	Client*		drawclientofpath(ulong);

static	char Enodrawimage[] =	"unknown id for draw image";
static	char Enodrawscreen[] =	"unknown id for draw screen";
static	char Eshortdraw[] =	"short draw message";
static	char Eshortread[] =	"draw read too short";
static	char Eimageexists[] =	"image id in use";
static	char Escreenexists[] =	"screen id in use";
static	char Edrawmem[] =	"out of memory: image";
static	char Ereadoutside[] =	"readimage outside image";
static	char Ewriteoutside[] =	"writeimage outside image";
static	char Enotfont[] =	"image not a font";
static	char Eindex[] =		"character index out of range";
static	char Enoclient[] =	"no such draw client";
static	char Enameused[] =	"image name in use";
static	char Enoname[] =	"no image with that name";
static	char Eoldname[] =	"named image no longer valid";
static	char Enamed[] = 	"image already has name";
static	char Ewrongname[] = 	"wrong name for image";

static int
drawgen(Chan *c, char *name, Dirtab *tab, int x, int s, Dir *dp)
{
	int t;
	Qid q;
	ulong path;
	Client *cl;

	USED(name);
	USED(tab);
	USED(x);
	q.vers = 0;

	if(s == DEVDOTDOT){
		switch(QID(c->qid)){
		case Qtopdir:
		case Q2nd:
			mkqid(&q, Qtopdir, 0, QTDIR);
			devdir(c, q, "#i", 0, eve, 0500, dp);
			break;
		case Q3rd:
			cl = drawclientofpath(c->qid.path);
			if(cl == nil)
				strcpy(up->genbuf, "??");
			else
				sprint(up->genbuf, "%d", cl->clientid);
			mkqid(&q, Q2nd, 0, QTDIR);
			devdir(c, q, up->genbuf, 0, eve, 0500, dp);
			break;
		default:
			panic("drawwalk %llux", c->qid.path);
		}
		return 1;
	}

	/*
	 * Top level directory contains the name of the device.
	 */
	t = QID(c->qid);
	/*
	 * Qscreen as well as Qtopdir, because devstat and devwalk hand
	 * this the FILE's qid and expect the parent directory's listing
	 * to be generated -- which is why the Q2nd case below also
	 * matches Qnew, and the Q3rd case matches Qctl. Without it a
	 * stat of /dev/screen failed with "devstat i 4" and every tool
	 * that stats before reading, which is most of them, reported the
	 * file as not existing.
	 */
	if(t == Qtopdir || t == Qscreen){
		switch(s){
		case 0:
			mkqid(&q, Q2nd, 0, QTDIR);
			devdir(c, q, "draw", 0, eve, 0555, dp);
			break;
		case 1:
			if(c->dev != 0)
				return -1;	/* a scope has no screen */
			/*
			 * screen: the display, as an image file. Length 0
			 * because it is not known until it is read and a
			 * directory entry that lied about it would be
			 * worse than one that says nothing.
			 */
			mkqid(&q, Qscreen, 0, QTFILE);
			devdir(c, q, "screen", 0, eve, 0444, dp);
			break;
		default:
			return -1;
		}
		return 1;
	}

	/*
	 * Second level contains "new" plus all the clients.
	 */
	if(t == Q2nd || t == Qnew){
		if(s == 0){
			mkqid(&q, Qnew, 0, QTFILE);
			devdir(c, q, "new", 0, eve, 0666, dp);
		}
		else if(s <= sdraw.nclient){
			cl = sdraw.client[s-1];
			if(cl == 0 || cl->scope != c->dev)
				return 0;
			sprint(up->genbuf, "%d", cl->clientid);
			mkqid(&q, (s<<QSHIFT)|Q3rd, 0, QTDIR);
			devdir(c, q, up->genbuf, 0, eve, 0555, dp);
			return 1;
		}
		else
			return -1;
		return 1;
	}

	/*
	 * Third level.
	 */
	path = c->qid.path&~((1<<QSHIFT)-1);	/* slot component */
	q.vers = c->qid.vers;
	q.type = QTFILE;
	switch(s){
	case 0:
		q.path = path|Qcolormap;
		devdir(c, q, "colormap", 0, eve, 0600, dp);
		break;
	case 1:
		q.path = path|Qctl;
		devdir(c, q, "ctl", 0, eve, 0600, dp);
		break;
	case 2:
		q.path = path|Qdata;
		devdir(c, q, "data", 0, eve, 0600, dp);
		break;
	case 3:
		q.path = path|Qrefresh;
		devdir(c, q, "refresh", 0, eve, 0400, dp);
		break;
	default:
		return -1;
	}
	return 1;
}

static
int
drawrefactive(void *a)
{
	Client *c;

	c = a;
	return c->refreshme || c->refresh!=0;
}

static
void
drawrefreshscreen(DImage *l, Client *client)
{
	while(l != nil && l->dscreen == nil)
		l = l->fromname;
	if(l != nil && l->dscreen->owner != client)
		l->dscreen->owner->refreshme = 1;
}

static
void
drawrefresh(Memimage *l, Rectangle r, void *v)
{
	Refx *x;
	DImage *d;
	Client *c;
	Refresh *ref;

	USED(l);
	if(v == 0)
		return;
	x = v;
	c = x->client;
	d = x->dimage;
	for(ref=c->refresh; ref; ref=ref->next)
		if(ref->dimage == d){
			combinerect(&ref->r, r);
			return;
		}
	ref = malloc(sizeof(Refresh));
	if(ref){
		ref->dimage = d;
		ref->r = r;
		ref->next = c->refresh;
		c->refresh = ref;
	}
}

static void
addflush(Rectangle r)
{
	int abb, ar, anbb;
	Rectangle nbb;

	if(sdraw.softscreen==0 || !rectclip(&r, screenimage->r))
		return;

	if(flushrect.min.x >= flushrect.max.x){
		flushrect = r;
		waste = 0;
		return;
	}
	nbb = flushrect;
	combinerect(&nbb, r);
	ar = Dx(r)*Dy(r);
	abb = Dx(flushrect)*Dy(flushrect);
	anbb = Dx(nbb)*Dy(nbb);
	/*
	 * Area of new waste is area of new bb minus area of old bb,
	 * less the area of the new segment, which we assume is not waste.
	 * This could be negative, but that's OK.
	 */
	waste += anbb-abb - ar;
	if(waste < 0)
		waste = 0;
	/*
	 * absorb if:
	 *	total area is small
	 *	waste is less than half total area
	 * 	rectangles touch
	 */
	if(anbb<=1024 || waste*2<anbb || rectXrect(flushrect, r)){
		flushrect = nbb;
		return;
	}
	/* emit current state */
	if(flushrect.min.x < flushrect.max.x)
		flushmemscreen(flushrect);
	flushrect = r;
	waste = 0;
}

static
void
dstflush(Memimage *dst, Rectangle r)
{
	Memlayer *l;

	if(dst == screenimage){
		combinerect(&flushrect, r);
		return;
	}
	l = dst->layer;
	if(l == nil)
		return;
	do{
		if(l->screen->image->data != screenimage->data)
			return;
		r = rectaddpt(r, l->delta);
		l = l->screen->image->layer;
	}while(l);
	addflush(r);
}

void
drawflush(void)
{
	if(flushrect.min.x < flushrect.max.x)
		flushmemscreen(flushrect);
	flushrect = Rect(10000, 10000, -10000, -10000);
}

static
int
drawcmp(char *a, char *b, int n)
{
	if(strlen(a) != n)
		return 1;
	return memcmp(a, b, n);
}

DName*
drawlookupname(ulong scope, int n, char *str)
{
	DName *name, *ename;

	name = sdraw.name;
	ename = &name[sdraw.nname];
	for(; name<ename; name++)
		if(name->scope == scope && drawcmp(name->name, str, n) == 0)
			return name;
	return 0;
}

static Scope*
drawscope(ulong id)
{
	Scope *s;

	for(s = sdraw.scopes; s != nil; s = s->next)
		if(s->id == id)
			return s;
	return nil;
}

/* the name str[0:n] as client sees it: its scope's, or one given it */
static DName*
drawfindname(Client *client, int n, char *str)
{
	DName *dn;
	Scope *s;
	int l;

	if(client->scope == 0)
		return drawlookupname(0, n, str);
	dn = drawlookupname(client->scope, n, str);
	if(dn != nil)
		return dn;
	s = drawscope(client->scope);
	if(s == nil)
		return nil;
	l = strlen(s->name);
	if(n > l+1 && memcmp(str, s->name, l) == 0 && str[l] == '.')
		return drawlookupname(0, n, str);
	return nil;
}

int
drawgoodname(DImage *d)
{
	DName *n;

	/* if window, validate the screen's own images */
	if(d->dscreen)
		if(drawgoodname(d->dscreen->dimage) == 0
		|| drawgoodname(d->dscreen->dfill) == 0)
			return 0;
	if(d->name == nil)
		return 1;
	n = drawlookupname(d->nscope, strlen(d->name), d->name);
	if(n==nil || n->vers!=d->vers)
		return 0;
	return 1;
}

DImage*
drawlookup(Client *client, int id, int checkname)
{
	DImage *d;

	d = client->dimage[id&HASHMASK];
	while(d){
		if(d->id == id){
			if(checkname && !drawgoodname(d))
				error(Eoldname);
			return d;
		}
		d = d->next;
	}
	return 0;
}

DScreen*
drawlookupdscreen(int id)
{
	DScreen *s;

	s = dscreen;
	while(s){
		if(s->id == id)
			return s;
		s = s->next;
	}
	return 0;
}

/*
 * May client change where the window di is on its screen, or among the
 * windows there ('o', 't')?  An unscoped client, any it holds, as ever.
 * A scoped one, only a window on a screen made in its scope: the window
 * it was given, which it has by a name of the machine's, is on a screen
 * of the machine's, where moving or raising it puts it over other
 * clients' windows.  A window manager run in the scope makes its screen
 * on that window and moves its own windows there, inside it.
 */
static void
drawplaceok(Client *client, DImage *di)
{
	DScreen *ds;
	Memscreen *scr;

	if(client->scope == 0 || di == nil || di->image->layer == nil)
		return;
	if(di->fromname != nil && di->nscope != client->scope)
		error(Eperm);
	scr = di->image->layer->screen;
	for(ds = dscreen; ds != nil; ds = ds->next)
		if(ds->screen == scr)
			break;
	if(ds == nil || ds->scope != client->scope)
		error(Eperm);
}

DScreen*
drawlookupscreen(Client *client, int id, CScreen **cs)
{
	CScreen *s;

	s = client->cscreen;
	while(s){
		if(s->dscreen->id == id){
			*cs = s;
			return s->dscreen;
		}
		s = s->next;
	}
	error(Enodrawscreen);
	return 0;
}

Memimage*
drawinstall(Client *client, int id, Memimage *i, DScreen *dscreen)
{
	DImage *d;

	d = malloc(sizeof(DImage));
	if(d == 0)
		return 0;
	d->id = id;
	d->ref = 1;
	d->name = 0;
	d->vers = 0;
	d->image = i;
	d->nfchar = 0;
	d->fchar = 0;
	d->fromname = 0;
	d->nscope = 0;
	d->dscreen = dscreen;
	d->next = client->dimage[id&HASHMASK];
	client->dimage[id&HASHMASK] = d;
	return i;
}

Memscreen*
drawinstallscreen(Client *client, DScreen *d, int id, DImage *dimage, DImage *dfill, int public)
{
	Memscreen *s;
	CScreen *c;

	c = malloc(sizeof(CScreen));
	if(dimage && dimage->image && dimage->image->chan == 0)
		panic("bad image %p in drawinstallscreen", dimage->image);

	if(c == 0)
		return 0;
	if(d == 0){
		d = malloc(sizeof(DScreen));
		if(d == 0){
			free(c);
			return 0;
		}
		s = malloc(sizeof(Memscreen));
		if(s == 0){
			free(c);
			free(d);
			return 0;
		}
		s->frontmost = 0;
		s->rearmost = 0;
		d->dimage = dimage;
		if(dimage){
			s->image = dimage->image;
			dimage->ref++;
		}
		d->dfill = dfill;
		if(dfill){
			s->fill = dfill->image;
			dfill->ref++;
		}
		d->ref = 0;
		d->id = id;
		d->screen = s;
		d->public = public;
		d->next = dscreen;
		d->owner = client;
		d->scope = client->scope;
		dscreen = d;
	}
	c->dscreen = d;
	d->ref++;
	c->next = client->cscreen;
	client->cscreen = c;
	return d->screen;
}

void
drawdelname(DName *name)
{
	int i;

	free(name->name);
	i = name-sdraw.name;
	memmove(name, name+1, (sdraw.nname-(i+1))*sizeof(DName));
	sdraw.nname--;
}

void
drawfreedscreen(DScreen *this)
{
	DScreen *ds, *next;

	this->ref--;
	if(this->ref < 0)
		print("negative ref in drawfreedscreen\n");
	if(this->ref > 0)
		return;
	ds = dscreen;
	if(ds == this){
		dscreen = this->next;
		goto Found;
	}
	while(next = ds->next){	/* assign = */
		if(next == this){
			ds->next = this->next;
			goto Found;
		}
		ds = next;
	}
	error(Enodrawimage);

    Found:
	if(this->dimage)
		drawfreedimage(this->dimage);
	if(this->dfill)
		drawfreedimage(this->dfill);
	free(this->screen);
	free(this);
}

void
drawfreedimage(DImage *dimage)
{
	int i;
	Memimage *l;
	DScreen *ds;

	dimage->ref--;
	if(dimage->ref < 0)
		print("negative ref in drawfreedimage\n");
	if(dimage->ref > 0)
		return;

	/* any names? */
	for(i=0; i<sdraw.nname; )
		if(sdraw.name[i].dimage == dimage)
			drawdelname(sdraw.name+i);
		else
			i++;
	if(dimage->fromname){	/* acquired by name; owned by someone else*/
		drawfreedimage(dimage->fromname);
		goto Return;
	}
	if(dimage->image == screenimage)	/* don't free the display */
		goto Return;
	ds = dimage->dscreen;
	if(ds){
		int onscreen;

		l = dimage->image;
		onscreen = l->data == screenimage->data;
		if(onscreen)
			dstflush(l->layer->screen->image, l->layer->screenr);
		if(l->layer->refreshfn == drawrefresh)	/* else true owner will clean up */
			free(l->layer->refreshptr);
		l->layer->refreshptr = nil;
		if(drawgoodname(dimage))
			memldelete(l);
		else
			memlfree(l);
		drawfreedscreen(ds);
		/*
		 * What was under the window is drawn now: show it.  A window
		 * freed by a client that had it by name (wm/osk's, from wm/wm)
		 * is freed with no visible flush after it, so the area waited
		 * for whatever flushed next: a phone showed the keyboard's keys
		 * where it had been hidden, though the screen's memory had
		 * the background.
		 */
		if(onscreen)
			drawflush();
	}else
		freememimage(dimage->image);
    Return:
	free(dimage->fchar);
	free(dimage);
}

void
drawuninstallscreen(Client *client, CScreen *this)
{
	CScreen *cs, *next;

	cs = client->cscreen;
	if(cs == this){
		client->cscreen = this->next;
		drawfreedscreen(this->dscreen);
		free(this);
		return;
	}
	while(next = cs->next){	/* assign = */
		if(next == this){
			cs->next = this->next;
			drawfreedscreen(this->dscreen);
			free(this);
			return;
		}
		cs = next;
	}
}

void
drawuninstall(Client *client, int id)
{
	DImage *d, *next;

	d = client->dimage[id&HASHMASK];
	if(d == 0)
		error(Enodrawimage);
	if(d->id == id){
		client->dimage[id&HASHMASK] = d->next;
		drawfreedimage(d);
		return;
	}
	while(next = d->next){	/* assign = */
		if(next->id == id){
			d->next = next->next;
			drawfreedimage(next);
			return;
		}
		d = next;
	}
	error(Enodrawimage);
}

void
drawaddname(Client *client, DImage *di, int n, char *str)
{
	DName *name, *ename, *new, *t;

	name = sdraw.name;
	ename = &name[sdraw.nname];
	for(; name<ename; name++)
		if(name->scope == client->scope && drawcmp(name->name, str, n) == 0)
			error(Enameused);
	t = smalloc((sdraw.nname+1)*sizeof(DName));
	memmove(t, sdraw.name, sdraw.nname*sizeof(DName));
	free(sdraw.name);
	sdraw.name = t;
	new = &sdraw.name[sdraw.nname++];
	new->name = smalloc(n+1);
	memmove(new->name, str, n);
	new->name[n] = 0;
	new->dimage = di;
	new->client = client;
	new->scope = client->scope;
	new->vers = ++sdraw.vers;
}

Client*
drawnewclient(void)
{
	Client *cl, **cp;
	int i;

	for(i=0; i<sdraw.nclient; i++){
		cl = sdraw.client[i];
		if(cl == 0)
			break;
	}
	if(i == sdraw.nclient){
		cp = malloc((sdraw.nclient+1)*sizeof(Client*));
		if(cp == 0)
			return 0;
		if(sdraw.nclient > 0)
			memmove(cp, sdraw.client, sdraw.nclient*sizeof(Client*));
		free(sdraw.client);
		sdraw.client = cp;
		sdraw.nclient++;
		cp[i] = 0;
	}
	cl = malloc(sizeof(Client));
	if(cl == 0)
		return 0;
	memset(cl, 0, sizeof(Client));
	cl->slot = i;
	cl->clientid = ++sdraw.clientid;
	cl->op = SoverD;
	sdraw.client[i] = cl;
	return cl;
}

static int
drawclientop(Client *cl)
{
	int op;

	op = cl->op;
	cl->op = SoverD;
	return op;
}
	
int
drawhasclients(void)
{
	/*
	 * if draw has ever been used, we can't resize the frame buffer,
	 * even if all clients have exited (nclients is cumulative); it's too
	 * hard to make work.
	 */
	return sdraw.nclient != 0;
}

Client*
drawclientofpath(ulong path)
{
	Client *cl;
	int slot;

	slot = CLIENTPATH(path);
	if(slot == 0)
		return nil;
	cl = sdraw.client[slot-1];
	if(cl==0 || cl->clientid==0)
		return nil;
	return cl;
}


Client*
drawclient(Chan *c)
{
	Client *client;

	client = drawclientofpath(c->qid.path);
	if(client == nil)
		error(Enoclient);
	return client;
}

Memimage*
drawimage(Client *client, uchar *a)
{
	DImage *d;

	d = drawlookup(client, BGLONG(a), 1);
	if(d == nil)
		error(Enodrawimage);
	return d->image;
}

void
drawrectangle(Rectangle *r, uchar *a)
{
	r->min.x = BGLONG(a+0*4);
	r->min.y = BGLONG(a+1*4);
	r->max.x = BGLONG(a+2*4);
	r->max.y = BGLONG(a+3*4);
}

void
drawpoint(Point *p, uchar *a)
{
	p->x = BGLONG(a+0*4);
	p->y = BGLONG(a+1*4);
}

Point
drawchar(Memimage *dst, Point p, Memimage *src, Point *sp, DImage *font, int index, int op)
{
	FChar *fc;
	Rectangle r;
	Point sp1;

	fc = &font->fchar[index];
	r.min.x = p.x+fc->left;
	r.min.y = p.y-(font->ascent-fc->miny);
	r.max.x = r.min.x+(fc->maxx-fc->minx);
	r.max.y = r.min.y+(fc->maxy-fc->miny);
	sp1.x = sp->x+fc->left;
	sp1.y = sp->y+fc->miny;
	memdraw(dst, r, src, sp1, font->image, Pt(fc->minx, fc->miny), op);
	p.x += fc->width;
	sp->x += fc->width;
	return p;
}

static int
initscreenimage(void)
{
	int width, depth;
	ulong chan;
	Rectangle r;

	if(screenimage != nil)
		return 1;

	/*
	 * Start the drawing library. Nothing here works without it, and
	 * the ways it does not work are quiet.
	 *
	 * memimageinit builds the replication tables memdraw converts
	 * depths with, the colour map, and four one-pixel replicated
	 * images -- memones, memzeros, memopaque, memtransparent. The
	 * emulator calls it from its own start-up; a kernel has no
	 * equivalent, and this file never called it, so on this port it
	 * had never run at all.
	 *
	 * That was survivable for most drawing, which is why it went
	 * unnoticed: every operation a CLIENT asks for carries its own
	 * mask image, and a 32-bit copy needs no replication table. What
	 * it broke is the drawing devdraw does on its OWN behalf, which
	 * passes memopaque -- and memopaque was nil, so those draws
	 * quietly did nothing.
	 *
	 * There is exactly one such path that matters, and it is the
	 * whole of text: loading a glyph into a font's cache image.
	 * Every layer above reported success. The font opened, the
	 * subfont loaded, the widths were right, the string advanced the
	 * correct number of pixels, and the screen stayed empty.
	 */
	memimageinit();

	screendata.base = nil;
	screendata.bdata = attachscreen(&r, &chan, &depth, &width, &sdraw.softscreen);
	if(screendata.bdata == nil)
		return 0;
	screendata.ref = 1;

	screenimage = allocmemimaged(r, chan, &screendata);
	if(screenimage == nil){
		/* RSC: BUG: detach screen */
		return 0;
	}

	screenimage->width = width;
	screenimage->clipr = r;
	return 1;
}

void
deletescreenimage(void)
{
	qlock(&sdraw.l);
	/* RSC: BUG: detach screen */
	if(screenimage)
		freememimage(screenimage);
	screenimage = nil;
	qunlock(&sdraw.l);
}

static Chan*
drawattach(char *spec)
{
	Chan *c;
	Scope *s;
	ulong id;

	id = 0;
	qlock(&sdraw.l);
	if(waserror()){
		qunlock(&sdraw.l);
		nexterror();
	}
	if(!initscreenimage())
		error("no frame buffer");
	if(spec != nil && spec[0] != '\0'){
		/* #i<spec>: a scope (above), made at its first attach */
		if(strlen(spec) > 64)
			error(Ebadarg);
		for(s = sdraw.scopes; s != nil; s = s->next)
			if(strcmp(s->name, spec) == 0)
				break;
		if(s == nil){
			/*
			 * Scopes are never freed (an id is never used again), so
			 * there are only so many: a program making specs without
			 * end does not grow the kernel's memory without end.
			 */
			if(sdraw.nscope >= Maxscope)
				error("too many draw scopes");
			sdraw.nscope++;
			s = smalloc(sizeof(Scope));
			s->name = smalloc(strlen(spec)+1);
			strcpy(s->name, spec);	/* Flawfinder: ignore -- sized above */
			s->id = ++sdraw.scopeid;
			s->next = sdraw.scopes;
			sdraw.scopes = s;
		}
		id = s->id;
	}
	qunlock(&sdraw.l);
	poperror();
	c = devattach('i', spec);
	c->dev = id;
	return c;
}

static Walkqid*
drawwalk(Chan *c, Chan *nc, char **name, int nname)
{
	if(screendata.bdata == nil)
		error("no frame buffer");
	return devwalk(c, nc, name, nname, 0, 0, drawgen);
}

static int
drawstat(Chan *c, uchar *db, int n)
{
	return devstat(c, db, n, 0, 0, drawgen);
}

static Chan*
drawopen(Chan *c, int omode)
{
	Client *cl;
	Client *volatile newcl;	/* set after waserror and used by its handler */
	uvlong path;

	if(c->qid.type & QTDIR)
		return devopen(c, omode, 0, 0, drawgen);

	newcl = nil;
	path = c->qid.path;
	qlock(&sdraw.l);
	if(waserror()){
		/*
		 * An open of new that fails once its client is made (no
		 * memory for a scope's image 0) gives the client back: the
		 * channel was not opened, so no close will, and each try
		 * kept a slot of the table for good.  Nothing has been
		 * installed in it: the image is what could not be made.
		 */
		if(newcl != nil){
			sdraw.client[newcl->slot] = 0;
			free(newcl);
			c->qid.path = path;
		}
		qunlock(&sdraw.l);
		nexterror();
	}

	if(QID(c->qid) == Qnew){
		if(c->dev != 0 && drawscope(c->dev) == nil)
			error(Eperm);
		cl = drawnewclient();
		if(cl == 0)
			error(Enodev);
		newcl = cl;
		cl->scope = c->dev;
		c->qid.path = Qctl|((cl->slot+1)<<QSHIFT);
	}

	switch(QID(c->qid)){
	case Qnew:
		break;

	case Qscreen:
		/* no client, nothing to allocate: it is just the screen */
		if(c->dev != 0)
			error(Eperm);
		break;

	case Qctl:
		cl = drawclient(c);
		if(cl->scope != c->dev)
			error(Eperm);
		if(cl->busy)
			error(Einuse);
		flushrect = Rect(10000, 10000, -10000, -10000);
		if(cl->scope == 0)
			drawinstall(cl, 0, screenimage, 0);
		else if(drawlookup(cl, 0, 0) == nil){
			/* a scope's image 0 is its own, not the screen */
			Memimage *z;

			z = allocmemimage(Rect(0, 0, 1, 1), screenimage->chan);
			if(z == nil)
				error(Edrawmem);
			memfillcolor(z, DBlack);
			if(drawinstall(cl, 0, z, 0) == nil){
				freememimage(z);
				error(Edrawmem);
			}
		}
		cl->busy = 1;
		incref(&cl->r);
		break;
	case Qcolormap:
	case Qdata:
	case Qrefresh:
		cl = drawclient(c);
		if(cl->scope != c->dev)
			error(Eperm);
		incref(&cl->r);
		break;
	}
	qunlock(&sdraw.l);
	poperror();
	c->mode = openmode(omode);
	c->flag |= COPEN;
	c->offset = 0;
	c->iounit = IOUNIT;
	return c;
}

static void
drawclose(Chan *c)
{
	int i;
	DImage *d, **dp;
	Client *cl;
	Refresh *r;

	if(QID(c->qid) < Qcolormap)	/* Qtopdir, Qnew, Q3rd, Q2nd have no client */
		return;
	qlock(&sdraw.l);
	if(waserror()){
		qunlock(&sdraw.l);
		nexterror();
	}

	cl = drawclient(c);
	if(QID(c->qid) == Qctl)
		cl->busy = 0;
	if((c->flag&COPEN) && (decref(&cl->r)==0)){
		while(r = cl->refresh){	/* assign = */
			cl->refresh = r->next;
			free(r);
		}
		/* free names */
		for(i=0; i<sdraw.nname; )
			if(sdraw.name[i].client == cl)
				drawdelname(sdraw.name+i);
			else
				i++;
		while(cl->cscreen)
			drawuninstallscreen(cl, cl->cscreen);
		/* all screens are freed, so now we can free images */
		dp = cl->dimage;
		for(i=0; i<NHASH; i++){
			while((d = *dp) != nil){
				*dp = d->next;
				drawfreedimage(d);
			}
			dp++;
		}
		sdraw.client[cl->slot] = 0;
		drawflush();	/* to erase visible, now dead windows */
		free(cl->path);
		free(cl);
	}
	qunlock(&sdraw.l);
	poperror();
}

/*
 * Serve /dev/screen. See the note in drawread.
 */
static long
drawreadscreen(void *a, long n, vlong off)
{
	Memimage *i;
	Rectangle r;
	uchar *p, *q;
	char hdr[5*12+1];
	char cbuf[16];
	int bpl, dy, hdrsz, y, k, o;
	vlong tot;
	long have;

	if(n <= 0 || off < 0)
		return 0;

	qlock(&sdraw.l);
	if(waserror()){
		qunlock(&sdraw.l);
		nexterror();
	}
	i = screenimage;
	if(i == nil)
		error(Enodrawimage);

	r = i->r;
	dy = Dy(r);
	bpl = bytesperline(r, i->depth);
	hdrsz = 5*12;
	tot = (vlong)hdrsz + (vlong)bpl * dy;

	if(off >= tot){
		qunlock(&sdraw.l);
		poperror();
		return 0;
	}
	if(off + n > tot)
		n = tot - off;

	/*
	 * The header, byte for byte as libdraw/writeimage.c writes it --
	 * minus its "compressed\n" prefix, since this is the
	 * uncompressed form, which readimage() accepts as the other of
	 * the two cases it handles.
	 *
	 * %11s and not %-11s: readimage tells a channel string from an
	 * old ldepth by looking for a non-space in the first ten bytes,
	 * and it then requires byte 11 to be a space. Right justification
	 * is what makes both true, and strtochan skips the leading
	 * blanks that leaves.
	 */
	chantostr(cbuf, i->chan);
	snprint(hdr, sizeof hdr, "%11s %11d %11d %11d %11d ",
		cbuf, r.min.x, r.min.y, r.max.x, r.max.y);

	p = a;
	have = 0;

	/* the header, or the part of it this read still wants */
	if(off < hdrsz){
		k = hdrsz - off;
		if(k > n)
			k = n;
		memmove(p, hdr + (int)off, k);
		p += k;
		have += k;
		off += k;
		n -= k;
	}

	/* then whole or partial rows */
	while(n > 0){
		o = (int)(off - hdrsz);
		y = o / bpl;
		k = bpl - (o % bpl);
		if(k > n)
			k = n;
		if(y >= dy)
			break;
		q = byteaddr(i, Pt(r.min.x, r.min.y + y)) + (o % bpl);
		memmove(p, q, k);
		p += k;
		have += k;
		off += k;
		n -= k;
	}

	qunlock(&sdraw.l);
	poperror();
	return have;
}

static int
drawctlformat(void *a, Client *cl, Memimage *i)
{
	char buf[16];
	int n;

	/* sprint writes a terminator; append the record's final space by hand. */
	n = sprint(a, "%11d %11d %11s %11d %11d %11d %11d %11d %11d %11d %11d %11d",
		cl->clientid, cl->infoid, chantostr(buf, i->chan), (i->flags&Frepl)==Frepl,
		i->r.min.x, i->r.min.y, i->r.max.x, i->r.max.y,
		i->clipr.min.x, i->clipr.min.y, i->clipr.max.x, i->clipr.max.y);
	((char*)a)[n++] = ' ';
	return n;
}

long
drawread(Chan *c, void *a, long n, vlong off)
{
#ifdef COLORMAP
	int index, m;
	ulong red, green, blue;
#endif
	Client *cl;
	uchar *p;
	Refresh *r;
	DImage *di;
	Memimage *i;
	ulong offset = off;

	USED(offset);
	if(c->qid.type & QTDIR)
		return devdirread(c, a, n, 0, 0, drawgen);

	/*
	 * /dev/screen -- the display as an image file.
	 *
	 * Handled before drawclient() because it has no client: it is the
	 * screen, not somebody's window, and anyone may read it.
	 *
	 * The format is Plan 9's uncompressed image file, which is what
	 * libdraw's readimage() parses and what every tool that turns one
	 * into a picture expects:
	 *
	 *	char	chan[12]	channel descriptor, blank padded
	 *	char	r[4][12]	min.x min.y max.x max.y, %11d and a space
	 *	uchar	data[]		bytesperline(r, depth) * Dy(r)
	 *
	 * Rows are copied one at a time rather than as one block, because
	 * the framebuffer's stride is the firmware's business and is
	 * routinely wider than the pixels: a screen 800 wide at 32 bits
	 * has 3200 bytes of pixels in a line that may be longer. Copying
	 * straight through would shear the picture by the difference.
	 *
	 * This exists so that "what is on the screen" is a question that
	 * can be answered from a shell rather than by asking someone to
	 * look at the panel. That it could not be answered any other way
	 * has already cost more than this device did.
	 */
	if(QID(c->qid) == Qscreen){
		if(c->dev != 0)
			error(Eperm);
		return drawreadscreen(a, n, off);
	}

	cl = drawclient(c);
	qlock(&sdraw.l);
	if(waserror()){
		qunlock(&sdraw.l);
		nexterror();
	}
	switch(QID(c->qid)){
	case Qctl:
		if(n < 12*12)
			error(Eshortread);
		if(cl->infoid < 0)
			error(Enodrawimage);
		if(cl->infoid == 0 && cl->scope == 0){
			i = screenimage;
			if(i == nil)
				error(Enodrawimage);
		}else{
			di = drawlookup(cl, cl->infoid, 1);
			if(di == nil)
				error(Enodrawimage);
			i = di->image;
		}
		n = drawctlformat(a, cl, i);
		cl->infoid = -1;
		break;

	case Qcolormap:
#ifdef COLORMAP
		drawactive(1);	/* to restore map from backup */
		p = malloc(4*12*256+1);
		if(p == 0)
			error(Enomem);
		m = 0;
		for(index = 0; index < 256; index++){
			getcolor(index, &red, &green, &blue);
			m += sprint((char*)p+m, "%11d %11lud %11lud %11lud\n", index, red>>24, green>>24, blue>>24);
		}
		n = readstr(offset, a, n, (char*)p);
		free(p);
#else
		n = 0;
#endif
		break;

	case Qdata:
		if(cl->readdata == nil)
			error("no draw data");
		if(n < cl->nreaddata)
			error(Eshortread);
		n = cl->nreaddata;
		memmove(a, cl->readdata, cl->nreaddata);
		free(cl->readdata);
		cl->readdata = nil;
		break;

	case Qrefresh:
		if(n < 5*4)
			error(Ebadarg);
		for(;;){
			if(cl->refreshme || cl->refresh)
				break;
			qunlock(&sdraw.l);
			if(waserror()){
				qlock(&sdraw.l);	/* restore lock for waserror() above */
				nexterror();
			}
			drawsleep(&cl->refrend, drawrefactive, cl);
			poperror();
			qlock(&sdraw.l);
		}
		p = a;
		while(cl->refresh && n>=5*4){
			r = cl->refresh;
			BPLONG(p+0*4, r->dimage->id);
			BPLONG(p+1*4, r->r.min.x);
			BPLONG(p+2*4, r->r.min.y);
			BPLONG(p+3*4, r->r.max.x);
			BPLONG(p+4*4, r->r.max.y);
			cl->refresh = r->next;
			free(r);
			p += 5*4;
			n -= 5*4;
		}
		cl->refreshme = 0;
		n = p-(uchar*)a;
	}
	qunlock(&sdraw.l);
	poperror();
	return n;
}

void
drawwakeall(void)
{
	Client *cl;
	int i;

	for(i=0; i<sdraw.nclient; i++){
		cl = sdraw.client[i];
		if(cl && (cl->refreshme || cl->refresh))
			drawwakeup(&cl->refrend);
	}
}

static long
drawwrite(Chan *c, void *a, long n, vlong off)
{
	Client *cl;
#ifdef COLORMAP
	char buf[128], *fields[4], *q;
	int i, m, red, green, blue, x;
#endif

	USED(off);
	if(c->qid.type & QTDIR)
		error(Eisdir);
	cl = drawclient(c);
	qlock(&sdraw.l);
	if(waserror()){
		drawwakeall();
		qunlock(&sdraw.l);
		nexterror();
	}
	switch(QID(c->qid)){
	case Qctl:
		if(n != 4)
			error("unknown draw control request");
		cl->infoid = BGLONG((uchar*)a);
		break;

	case Qcolormap:
		if(cl->scope != 0)
			error(Eperm);	/* the colour map is the machine's */
#ifdef COLORMAP
		drawactive(1);	/* to restore map from backup */
		m = n;
		n = 0;
		while(m > 0){
			x = m;
			if(x > sizeof(buf)-1)
				x = sizeof(buf)-1;
			q = memccpy(buf, a, '\n', x);
			if(q == 0)
				break;
			i = q-buf;
			n += i;
			a = (char*)a + i;
			m -= i;
			*q = 0;
			if(tokenize(buf, fields, nelem(fields)) != 4)
				error(Ebadarg);
			i = strtoul(fields[0], 0, 0);
			red = strtoul(fields[1], 0, 0);
			green = strtoul(fields[2], 0, 0);
			blue = strtoul(fields[3], &q, 0);
			if(fields[3] == q)
				error(Ebadarg);
			if(red>255 || green>255 || blue>255 || i<0 || i>255)
				error(Ebadarg);
			red |= red<<8;
			red |= red<<16;
			green |= green<<8;
			green |= green<<16;
			blue |= blue<<8;
			blue |= blue<<16;
			setcolor(i, red, green, blue);
		}
#else
		n = 0;
#endif
		break;

	case Qdata:
		drawmesg(cl, a, n);
		drawwakeall();
		break;

	default:
		error(Ebadusefd);
	}
	qunlock(&sdraw.l);
	poperror();
	return n;
}

uchar*
drawcoord(uchar *p, uchar *maxp, int oldx, int *newx)
{
	int b, x;

	if(p >= maxp)
		error(Eshortdraw);
	b = *p++;
	x = b & 0x7F;
	if(b & 0x80){
		if(p+1 >= maxp)
			error(Eshortdraw);
		x |= *p++ << 7;
		x |= *p++ << 15;
		if(x & (1<<22))
			x |= ~0<<23;
	}else{
		if(b & 0x40)
			x |= ~0<<7;
		x += oldx;
	}
	*newx = x;
	return p;
}

static void
printmesg(char *fmt, uchar *a, int plsprnt)
{
	USED(plsprnt);
	USED(fmt);
	USED(a);
}

/*
 * Draw a batch of operations, and put the software cursor back at the
 * end if anything took it off.
 *
 * It used to come off for the whole of every batch, which is always
 * right and, the cursor living in scanout memory, blinks it at the rate
 * anything on the screen animates (#654). The question "does this
 * overlap the cursor" does have a right place, and it is not here: it
 * is memdraw's hwdraw() hook, which sees every operation's destination,
 * source and mask, and which the platform defines (os/fb/screen.c,
 * after the Plan 9 Pi port). That takes the cursor off for exactly the
 * operations that meet it. This puts it back.
 */
static void drawmesg1(Client*, void*, int);

void
drawmesg(Client *client, void *av, int n)
{
	if(waserror()){
		swcursorshow();
		nexterror();
	}
	drawmesg1(client, av, n);
	poperror();
	swcursorshow();
}

static void
drawmesg1(Client *client, void *av, int n)
{
	int c, op, repl, m, y, dstid, scrnid, ni, ci, j, nw, e0, e1, ox, oy, esize, oesize, doflush;
	uchar *u, *a, refresh;
	char *fmt;
	ulong value, chan;
	Rectangle r, clipr;
	Point p, q, *pp, sp;
	Memimage *i, *dst, *src, *mask;
	Memimage *l, **lp;
	Memscreen *scrn;
	DImage *font, *ll, *di, *ddst, *dsrc;
	DName *dn;
	DScreen *dscrn;
	FChar *fc;
	Refx *refx;
	CScreen *cs;
	Refreshfn reffn;
	Warp warp;

	a = av;
	m = 0;
	fmt = nil;
	if(waserror()){
		if(fmt) printmesg(fmt, a, 1);
	/*	iprint("error: %s\n", up->env->errstr);	*/
		nexterror();
	}
	while((n-=m) > 0){
		USED(fmt);
		a += m;
		switch(*a){
		default:
			error("bad draw command");
		/* new allocate: 'b' id[4] screenid[4] refresh[1] chan[4] repl[1] R[4*4] clipR[4*4] rrggbbaa[4] */
		case 'b':
			printmesg(fmt="LLbLbRRL", a, 0);
			m = 1+4+4+1+4+1+4*4+4*4+4;
			if(n < m)
				error(Eshortdraw);
			dstid = BGLONG(a+1);
			scrnid = BGSHORT(a+5);
			refresh = a[9];
			chan = BGLONG(a+10);
			repl = a[14];
			drawrectangle(&r, a+15);
			drawrectangle(&clipr, a+31);
			value = BGLONG(a+47);
			if(drawlookup(client, dstid, 0))
				error(Eimageexists);
			if(scrnid){
				dscrn = drawlookupscreen(client, scrnid, &cs);
				scrn = dscrn->screen;
				if(repl || chan!=scrn->image->chan)
					error("image parameters incompatible with screen");
				reffn = nil;
				switch(refresh){
				case Refbackup:
					break;
				case Refnone:
					reffn = memlnorefresh;
					break;
				case Refmesg:
					reffn = drawrefresh;
					break;
				default:
					error("unknown refresh method");
				}
				l = memlalloc(scrn, r, reffn, 0, value);
				if(l == 0)
					error(Edrawmem);
				dstflush(l->layer->screen->image, l->layer->screenr);
				l->clipr = clipr;
				rectclip(&l->clipr, r);
				if(drawinstall(client, dstid, l, dscrn) == 0){
					memldelete(l);
					error(Edrawmem);
				}
				dscrn->ref++;
				if(reffn){
					refx = nil;
					if(reffn == drawrefresh){
						refx = malloc(sizeof(Refx));
						if(refx == 0){
							drawuninstall(client, dstid);
							error(Edrawmem);
						}
						if(waserror()){
							free(refx);
							nexterror();
						}
						refx->client = client;
						refx->dimage = drawlookup(client, dstid, 1);
						poperror();
					}
					memlsetrefresh(l, reffn, refx);
				}
				continue;
			}
			i = allocmemimage(r, chan);
			if(i == 0)
				error(Edrawmem);
			if(repl)
				i->flags |= Frepl;
			i->clipr = clipr;
			if(!repl)
				rectclip(&i->clipr, r);
			if(drawinstall(client, dstid, i, 0) == 0){
				freememimage(i);
				error(Edrawmem);
			}
			memfillcolor(i, value);
			continue;

		/* allocate screen: 'A' id[4] imageid[4] fillid[4] public[1] */
		case 'A':
			printmesg(fmt="LLLb", a, 1);
			m = 1+4+4+4+1;
			if(n < m)
				error(Eshortdraw);
			dstid = BGLONG(a+1);
			if(dstid == 0)
				error(Ebadarg);
			if(drawlookupdscreen(dstid))
				error(Escreenexists);
			ddst = drawlookup(client, BGLONG(a+5), 1);
			dsrc = drawlookup(client, BGLONG(a+9), 1);
			if(ddst==0 || dsrc==0)
				error(Enodrawimage);
			if(drawinstallscreen(client, 0, dstid, ddst, dsrc, a[13]) == 0)
				error(Edrawmem);
			continue;

		/* set repl and clip: 'c' dstid[4] repl[1] clipR[4*4] */
		case 'c':
			printmesg(fmt="LbR", a, 0);
			m = 1+4+1+4*4;
			if(n < m)
				error(Eshortdraw);
			ddst = drawlookup(client, BGLONG(a+1), 1);
			if(ddst == nil)
				error(Enodrawimage);
			if(ddst->name)
				error("cannot change repl/clipr of shared image");
			dst = ddst->image;
			if(a[5])
				dst->flags |= Frepl;
			drawrectangle(&dst->clipr, a+6);
			continue;

		/* draw: 'd' dstid[4] srcid[4] maskid[4] R[4*4] P[2*4] P[2*4] */
		case 'd':
			printmesg(fmt="LLLRPP", a, 0);
			m = 1+4+4+4+4*4+2*4+2*4;
			if(n < m)
				error(Eshortdraw);
			dst = drawimage(client, a+1);
			src = drawimage(client, a+5);
			mask = drawimage(client, a+9);
			drawrectangle(&r, a+13);
			drawpoint(&p, a+29);
			drawpoint(&q, a+37);
			op = drawclientop(client);
			memdraw(dst, r, src, p, mask, q, op);
			dstflush(dst, r);
			continue;

		/* toggle debugging: 'D' val[1] */
		case 'D':
			printmesg(fmt="b", a, 0);
			m = 1+1;
			if(n < m)
				error(Eshortdraw);
			if(client->scope != 0)
				error(Eperm);
			drawdebug = a[1];
			continue;

		/* ellipse: 'e' dstid[4] srcid[4] center[2*4] a[4] b[4] thick[4] sp[2*4] alpha[4] phi[4]*/
		case 'e':
		case 'E':
			printmesg(fmt="LLPlllPll", a, 0);
			m = 1+4+4+2*4+4+4+4+2*4+2*4;
			if(n < m)
				error(Eshortdraw);
			dst = drawimage(client, a+1);
			src = drawimage(client, a+5);
			drawpoint(&p, a+9);
			e0 = BGLONG(a+17);
			e1 = BGLONG(a+21);
			if(e0<0 || e1<0)
				error("invalid ellipse semidiameter");
			j = BGLONG(a+25);
			if(j < 0)
				error("negative ellipse thickness");
			drawpoint(&sp, a+29);
			c = j;
			if(*a == 'E')
				c = -1;
			ox = BGLONG(a+37);
			oy = BGLONG(a+41);
			op = drawclientop(client);
			/* high bit indicates arc angles are present */
			if(ox & (1<<31)){
				if((ox & (1<<30)) == 0)
					ox &= ~(1<<31);
				memarc(dst, p, e0, e1, c, src, sp, ox, oy, op);
			}else
				memellipse(dst, p, e0, e1, c, src, sp, op);
			dstflush(dst, Rect(p.x-e0-j, p.y-e1-j, p.x+e0+j+1, p.y+e1+j+1));
			continue;

		/* free: 'f' id[4] */
		case 'f':
			printmesg(fmt="L", a, 1);
			m = 1+4;
			if(n < m)
				error(Eshortdraw);
			ll = drawlookup(client, BGLONG(a+1), 0);
			if(ll && ll->dscreen && ll->dscreen->owner != client)
				ll->dscreen->owner->refreshme = 1;
			drawuninstall(client, BGLONG(a+1));
			continue;

		/* free screen: 'F' id[4] */
		case 'F':
			printmesg(fmt="L", a, 1);
			m = 1+4;
			if(n < m)
				error(Eshortdraw);
			drawlookupscreen(client, BGLONG(a+1), &cs);
			drawuninstallscreen(client, cs);
			continue;

		/* initialize font: 'i' fontid[4] nchars[4] ascent[1] */
		case 'i':
			printmesg(fmt="Llb", a, 1);
			m = 1+4+4+1;
			if(n < m)
				error(Eshortdraw);
			dstid = BGLONG(a+1);
			dst = drawimage(client, a+1);
			if(dstid == 0 || dst == screenimage)
				error("cannot use display as font");
			font = drawlookup(client, dstid, 1);
			if(font == 0)
				error(Enodrawimage);
			if(font->image->layer)
				error("cannot use window as font");
			ni = BGLONG(a+5);
			if(ni<=0 || ni>4096)
				error("bad font size (4096 chars max)");
			free(font->fchar);	/* should we complain if non-zero? */
			font->fchar = malloc(ni*sizeof(FChar));
			if(font->fchar == 0)
				error(Enomem);
			memset(font->fchar, 0, ni*sizeof(FChar));
			font->nfchar = ni;
			font->ascent = a[9];
			continue;

		/* load character: 'l' fontid[4] srcid[4] index[2] R[4*4] P[2*4] left[1] width[1] */
		case 'l':
			printmesg(fmt="LLSRPbb", a, 0);
			m = 1+4+4+2+4*4+2*4+1+1;
			if(n < m)
				error(Eshortdraw);
			font = drawlookup(client, BGLONG(a+1), 1);
			if(font == 0)
				error(Enodrawimage);
			if(font->nfchar == 0)
				error(Enotfont);
			src = drawimage(client, a+5);
			ci = BGSHORT(a+9);
			if(ci >= font->nfchar)
				error(Eindex);
			drawrectangle(&r, a+11);
			drawpoint(&p, a+27);
			memdraw(font->image, r, src, p, memopaque, p, S);
			fc = &font->fchar[ci];
			fc->minx = r.min.x;
			fc->maxx = r.max.x;
			fc->miny = r.min.y;
			fc->maxy = r.max.y;
			fc->left = a[35];
			fc->width = a[36];
			continue;

		/* draw line: 'L' dstid[4] p0[2*4] p1[2*4] end0[4] end1[4] radius[4] srcid[4] sp[2*4] */
		case 'L':
			printmesg(fmt="LPPlllLP", a, 0);
			m = 1+4+2*4+2*4+4+4+4+4+2*4;
			if(n < m)
				error(Eshortdraw);
			dst = drawimage(client, a+1);
			drawpoint(&p, a+5);
			drawpoint(&q, a+13);
			e0 = BGLONG(a+21);
			e1 = BGLONG(a+25);
			j = BGLONG(a+29);
			if(j < 0)
				error("negative line width");
			src = drawimage(client, a+33);
			drawpoint(&sp, a+37);
			op = drawclientop(client);
			memline(dst, p, q, e0, e1, j, src, sp, op);
			/* avoid memlinebbox if possible */
			if(dst == screenimage || dst->layer!=nil){
				/* BUG: this is terribly inefficient: update maximal containing rect*/
				r = memlinebbox(p, q, e0, e1, j);
				dstflush(dst, insetrect(r, -(1+1+j)));
			}
			continue;

		/* create image mask: 'm' newid[4] id[4] */
/*
 *
		case 'm':
			printmesg("LL", a, 0);
			m = 4+4;
			if(n < m)
				error(Eshortdraw);
			break;
 *
 */

		/* attach to a named image: 'n' dstid[4] j[1] name[j] */
		case 'n':
			printmesg(fmt="Lz", a, 0);
			m = 1+4+1;
			if(n < m)
				error(Eshortdraw);
			j = a[5];
			if(j == 0)	/* give me a non-empty name please */
				error(Eshortdraw);
			m += j;
			if(n < m)
				error(Eshortdraw);
			dstid = BGLONG(a+1);
			if(drawlookup(client, dstid, 0))
				error(Eimageexists);
			dn = drawfindname(client, j, (char*)a+6);
			if(dn == nil)
				error(Enoname);
			if(drawinstall(client, dstid, dn->dimage->image, 0) == 0)
				error(Edrawmem);
			di = drawlookup(client, dstid, 0);
			if(di == 0)
				error("draw: cannot happen");
			di->vers = dn->vers;
			di->nscope = dn->scope;
			di->name = smalloc(j+1);
			di->fromname = dn->dimage;
			di->fromname->ref++;
			memmove(di->name, a+6, j);
			di->name[j] = 0;
			client->infoid = dstid;
			continue;

		/* name an image: 'N' dstid[4] in[1] j[1] name[j] */
		case 'N':
			printmesg(fmt="Lbz", a, 0);
			m = 1+4+1+1;
			if(n < m)
				error(Eshortdraw);
			c = a[5];
			j = a[6];
			if(j == 0)	/* give me a non-empty name please */
				error(Eshortdraw);
			m += j;
			if(n < m)
				error(Eshortdraw);
			di = drawlookup(client, BGLONG(a+1), 0);
			if(di == 0)
				error(Enodrawimage);
			if(di->name)
				error(Enamed);
			if(c)
				drawaddname(client, di, j, (char*)a+7);
			else{
				dn = drawlookupname(client->scope, j, (char*)a+7);
				if(dn == nil)
					error(Enoname);
				if(dn->dimage != di)
					error(Ewrongname);
				drawdelname(dn);
			}
			continue;

		/* position window: 'o' id[4] r.min [2*4] screenr.min [2*4] */
		case 'o':
			printmesg(fmt="LPP", a, 0);
			m = 1+4+2*4+2*4;
			if(n < m)
				error(Eshortdraw);
			dst = drawimage(client, a+1);
			if(dst->layer){
				drawplaceok(client, drawlookup(client, BGLONG(a+1), 0));
				drawpoint(&p, a+5);
				drawpoint(&q, a+13);
				r = dst->layer->screenr;
				ni = memlorigin(dst, p, q);
				if(ni < 0)
					error("image origin failed");
				if(ni > 0){
					dstflush(dst->layer->screen->image, r);
					dstflush(dst->layer->screen->image, dst->layer->screenr);
					ll = drawlookup(client, BGLONG(a+1), 1);
					drawrefreshscreen(ll, client);
				}
			}
			continue;

		/* set compositing operator for next draw operation: 'O' op */
		case 'O':
			printmesg(fmt="b", a, 0);
			m = 1+1;
			if(n < m)
				error(Eshortdraw);
			client->op = a[1];
			continue;

		/* path, more of: 'U' n[2] path[n] */
		case 'U':
			m = 1+2;
			if(n < m)
				error(Eshortdraw);
			c = BGSHORT(a+1);
			if(n < m+c)
				error(Eshortdraw);
			if(client->npath+c > Maxpath)
				error("path too long");
			u = realloc(client->path, client->npath+c);
			if(u == nil && c > 0)
				error(Enomem);
			client->path = u;
			memmove(client->path+client->npath, a+m, c);
			client->npath += c;
			m += c;
			continue;

		/* fill path: 'G' dstid[4] srcid[4] sp[2*4] wind[4] n[2] path[n] */
		/* stroke path: 'g' dstid[4] srcid[4] sp[2*4] width[4] cap[4] join[4] miter[4] n[2] path[n] */
		case 'G':
		case 'g':
			m = 1+4+4+2*4+4+2;
			if(*a == 'g')
				m += 3*4;
			if(n < m)
				error(Eshortdraw);
			dst = drawimage(client, a+1);
			src = drawimage(client, a+5);
			drawpoint(&sp, a+9);
			c = BGSHORT(a+m-2);
			if(n < m+c)
				error(Eshortdraw);
			if(client->npath+c > Maxpath)
				error("path too long");
			u = realloc(client->path, client->npath+c);
			if(u == nil && client->npath+c > 0)
				error(Enomem);
			client->path = u;
			memmove(client->path+client->npath, a+m, c);
			ni = client->npath+c;
			client->npath = 0;
			op = drawclientop(client);
			if(*a == 'G')
				fmt = memfillpath(dst, client->path, ni, BGLONG(a+17), src, sp, op, &r);
			else
				fmt = memstrokepath(dst, client->path, ni, BGLONG(a+17), BGLONG(a+21),
					BGLONG(a+25), BGLONG(a+29), src, sp, op, &r);
			if(fmt != nil)
				error(fmt);
			dstflush(dst, r);
			m += c;
			continue;

		/* filled polygon: 'P' dstid[4] n[2] wind[4] ignore[2*4] srcid[4] sp[2*4] p0[2*4] dp[2*2*n] */
		/* polygon: 'p' dstid[4] n[2] end0[4] end1[4] radius[4] srcid[4] sp[2*4] p0[2*4] dp[2*2*n] */
		case 'p':
		case 'P':
			printmesg(fmt="LslllLPP", a, 0);
			m = 1+4+2+4+4+4+4+2*4;
			if(n < m)
				error(Eshortdraw);
			dst = drawimage(client, a+1);
			ni = BGSHORT(a+5);
			if(ni < 0)
				error("negative count in polygon");
			e0 = BGLONG(a+7);
			e1 = BGLONG(a+11);
			j = 0;
			if(*a == 'p'){
				j = BGLONG(a+15);
				if(j < 0)
					error("negative polygon line width");
			}
			src = drawimage(client, a+19);
			drawpoint(&sp, a+23);
			drawpoint(&p, a+31);
			ni++;
			pp = malloc(ni*sizeof(Point));
			if(pp == nil)
				error(Enomem);
			if(waserror()){
				free(pp);
				nexterror();
			}
			doflush = 0;
			if(dst == screenimage || (dst->layer && dst->layer->screen->image->data == screenimage->data))
				doflush = 1;	/* simplify test in loop */
			ox = oy = 0;
			esize = 0;
			u = a+m;
			for(y=0; y<ni; y++){
				q = p;
				oesize = esize;
				u = drawcoord(u, a+n, ox, &p.x);
				u = drawcoord(u, a+n, oy, &p.y);
				ox = p.x;
				oy = p.y;
				if(doflush){
					esize = j+1;	/* +1: the anti-aliased edge of a diagonal */
					if(*a == 'p'){
						if(y == 0){
							c = memlineendsize(e0);
							if(c > esize)
								esize = c;
						}
						if(y == ni-1){
							c = memlineendsize(e1);
							if(c > esize)
								esize = c;
						}
					}
					if(*a=='P' && e0!=1 && e0 !=~0)
						r = dst->clipr;
					else if(y > 0){
						r = Rect(q.x-oesize, q.y-oesize, q.x+oesize+1, q.y+oesize+1);
						combinerect(&r, Rect(p.x-esize, p.y-esize, p.x+esize+1, p.y+esize+1));
					}
					if(rectclip(&r, dst->clipr))		/* should perhaps be an arg to dstflush */
						dstflush(dst, r);
				}
				pp[y] = p;
			}
			if(y == 1)
				dstflush(dst, Rect(p.x-esize, p.y-esize, p.x+esize+1, p.y+esize+1));
			op = drawclientop(client);
			if(*a == 'p')
				mempoly(dst, pp, ni, e0, e1, j, src, sp, op);
			else
				memfillpoly(dst, pp, ni, e0, src, sp, op);
			poperror();
			free(pp);
			m = u-a;
			continue;

		/* read: 'r' id[4] R[4*4] */
		case 'r':
			printmesg(fmt="LR", a, 0);
			m = 1+4+4*4;
			if(n < m)
				error(Eshortdraw);
			i = drawimage(client, a+1);
			drawrectangle(&r, a+5);
			if(!rectinrect(r, i->r))
				error(Ereadoutside);
			c = bytesperline(r, i->depth);
			c *= Dy(r);
			free(client->readdata);
			client->readdata = mallocz(c, 0);
			if(client->readdata == nil)
				error("readimage malloc failed");
			/* and a reader of the screen should not be handed the cursor */
			if(screenimage != nil && i->data == screenimage->data)
				swcursorhide();
			client->nreaddata = memunload(i, r, client->readdata, c);
			if(client->nreaddata < 0){
				free(client->readdata);
				client->readdata = nil;
				error("bad readimage call");
			}
			continue;

		/* string: 's' dstid[4] srcid[4] fontid[4] P[2*4] clipr[4*4] sp[2*4] ni[2] ni*(index[2]) */
		/* stringbg: 'x' dstid[4] srcid[4] fontid[4] P[2*4] clipr[4*4] sp[2*4] ni[2] bgid[4] bgpt[2*4] ni*(index[2]) */
		case 's':
		case 'x':
			printmesg(fmt="LLLPRPs", a, 0);
			m = 1+4+4+4+2*4+4*4+2*4+2;
			if(*a == 'x')
				m += 4+2*4;
			if(n < m)
				error(Eshortdraw);

			dst = drawimage(client, a+1);
			src = drawimage(client, a+5);
			font = drawlookup(client, BGLONG(a+9), 1);
			if(font == 0)
				error(Enodrawimage);
			if(font->nfchar == 0)
				error(Enotfont);
			drawpoint(&p, a+13);
			drawrectangle(&r, a+21);
			drawpoint(&sp, a+37);
			ni = BGSHORT(a+45);
			u = a+m;
			m += ni*2;
			if(n < m)
				error(Eshortdraw);
			clipr = dst->clipr;
			dst->clipr = r;
			if(waserror()){
				dst->clipr = clipr;
				nexterror();
			}
			op = drawclientop(client);
			if(*a == 'x'){
				/* paint background */
				l = drawimage(client, a+47);
				drawpoint(&q, a+51);
				r.min.x = p.x;
				r.min.y = p.y-font->ascent;
				r.max.x = p.x;
				r.max.y = r.min.y+Dy(font->image->r);
				j = ni;
				while(--j >= 0){
					ci = BGSHORT(u);
					if(ci<0 || ci>=font->nfchar){
						error(Eindex);
					}
					r.max.x += font->fchar[ci].width;
					u += 2;
				}
				memdraw(dst, r, l, q, memopaque, ZP, op);
				u -= 2*ni;
			}
			q = p;
			while(--ni >= 0){
				ci = BGSHORT(u);
				if(ci<0 || ci>=font->nfchar){
					error(Eindex);
				}
				q = drawchar(dst, q, src, &sp, font, ci, op);
				u += 2;
			}
			dst->clipr = clipr;
			poperror();
			p.y -= font->ascent;
			dstflush(dst, Rect(p.x, p.y, q.x, p.y+Dy(font->image->r)));
			continue;

		/* use public screen: 'S' id[4] chan[4] */
		case 'S':
			printmesg(fmt="Ll", a, 0);
			m = 1+4+4;
			if(n < m)
				error(Eshortdraw);
			dstid = BGLONG(a+1);
			if(dstid == 0)
				error(Ebadarg);
			dscrn = drawlookupdscreen(dstid);
			if(dscrn==0 || (dscrn->owner!=client
			&& (dscrn->public==0 || dscrn->scope!=client->scope)))
				error(Enodrawscreen);
			if(dscrn->screen->image->chan != BGLONG(a+5))
				error("inconsistent chan");
			if(drawinstallscreen(client, dscrn, 0, 0, 0, 0) == 0)
				error(Edrawmem);
			continue;

		/* top or bottom windows: 't' top[1] nw[2] n*id[4] */
		case 't':
			printmesg(fmt="bsL", a, 0);
			m = 1+1+2;
			if(n < m)
				error(Eshortdraw);
			nw = BGSHORT(a+2);
			if(nw < 0)
				error(Ebadarg);
			if(nw == 0)
				continue;
			m += nw*4;
			if(n < m)
				error(Eshortdraw);
			lp = malloc(nw*sizeof(Memimage*));
			if(lp == 0)
				error(Enomem);
			if(waserror()){
				free(lp);
				nexterror();
			}
			for(j=0; j<nw; j++){
				lp[j] = drawimage(client, a+1+1+2+j*4);
				if(lp[j]->layer == 0)
					error("images are not windows");
				if(lp[j]->layer->screen != lp[0]->layer->screen)
					error("images not on same screen");
				drawplaceok(client, drawlookup(client, BGLONG(a+1+1+2+j*4), 0));
			}
			if(a[1])
				memltofrontn(lp, nw);
			else
				memltorearn(lp, nw);
			if(lp[0]->layer->screen->image->data == screenimage->data)
				for(j=0; j<nw; j++)
					dstflush(lp[j]->layer->screen->image, lp[j]->layer->screenr);
			ll = drawlookup(client, BGLONG(a+1+1+2), 1);
			drawrefreshscreen(ll, client);
			poperror();
			free(lp);
			continue;

		/* visible: 'v' */
		case 'v':
			printmesg(fmt="", a, 0);
			m = 1;
			drawflush();
			continue;

		/*
		 * affine warp, as 9front has it (affinewarp(2)):
		 * 'w' dstid[4] P[2*4] R[4*4] srcid[4] P[2*4] mskid[4] P[2*4] M[3*3*4] flags[1]
		 * M is the inverse map in 19.13 fixed point; flags bit 0
		 * smooths (bilinear), the rest are mkwarp's.
		 */
		case 'w':
			printmesg(fmt="LPRLPLPb", a, 0);
			m = 1+4+2*4+4*4+4+2*4+4+2*4+3*3*4+1;
			if(n < m)
				error(Eshortdraw);
			dst = drawimage(client, a+1);
			drawpoint(&p, a+5);
			drawrectangle(&r, a+13);
			src = drawimage(client, a+29);
			drawpoint(&sp, a+33);
			mask = drawimage(client, a+41);
			drawpoint(&q, a+45);
			for(ni = 0; ni < 9; ni++)
				warp.m[ni/3][ni%3] = (int)BGLONG(a+53+4*ni);
			warp.flags = a[53+3*3*4] >> 1;
			if(!warpok(&warp))
				error("warp matrix out of range");
			op = drawclientop(client);
			memlaffinewarp(dst, p, r, src, sp, mask, q, &warp, a[53+3*3*4]&1, op);
			dstflush(dst, r);
			continue;

		/* write: 'y' id[4] R[4*4] data[x*1] */
		/* write from compressed data: 'Y' id[4] R[4*4] data[x*1] */
		case 'y':
		case 'Y':
			printmesg(fmt="LR", a, 0);
		//	iprint("load %c\n", *a);
			m = 1+4+4*4;
			if(n < m)
				error(Eshortdraw);
			dst = drawimage(client, a+1);
			drawrectangle(&r, a+5);
			if(!rectinrect(r, dst->r))
				error(Ewriteoutside);
			/*
			 * memload writes pixels without going through memdraw,
			 * so hwdraw never sees it: take the software cursor
			 * off first if this is the screen or a window on it
			 * (they share the screen's data). drawmesg puts it back.
			 */
			if(screenimage != nil && dst->data == screenimage->data)
				swcursorhide();
			y = memload(dst, r, a+m, n-m, *a=='Y');
			if(y < 0)
				error("bad writeimage call");
			dstflush(dst, r);
			m += y;
			continue;
		}
	}
	poperror();
}

int
drawlsetrefresh(ulong qidpath, int id, void *reffn, void *refx)
{
	DImage *d;
	Memimage *i;
	Client *client;

	client = drawclientofpath(qidpath);
	if(client == 0)
		return 0;
	d = drawlookup(client, id, 0);
	if(d == nil)
		return 0;
	i = d->image;
	if(i->layer == nil)
		return 0;
	return memlsetrefresh(i, reffn, refx);
}

/* the emulator's window code draws the screen under the device's lock */
void
drawqlock(void)
{
	qlock(&sdraw.l);
}

void
drawqunlock(void)
{
	qunlock(&sdraw.l);
}

void
interf(void)
{
	/* force it to load */
	drawreplxy(0, 0, 0);
}
