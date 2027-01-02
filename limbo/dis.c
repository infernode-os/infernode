#include "limbo.h"
#include "mp.h"
#include "libsec.h"

static	void	disbig(long, Long);
static	void	disbyte(long, int);
static	void	disbytes(long, void*, int);
static	void	disdatum(long, Node*);
static	void	disflush(int, long, long);
static	void	disint(long, long);
static	void	disreal(long, Real);
static	void	disstring(long, Sym*);

static	uchar	*cache;
static	int	ncached;
static	int	ndatum;
static	int	startoff;
static	int	lastoff;
static	int	lastkind;
static	int	lencache;

void
discon(long val)
{
	if(val >= -64 && val <= 63) {
		Bputc(bout, val & ~0x80);
		return;
	}
	if(val >= -8192 && val <= 8191) {
		Bputc(bout, ((val>>8) & ~0xC0) | 0x80);
		Bputc(bout, val);
		return;
	}
	if(val < 0 && ((val >> 29) & 0x7) != 7
	|| val > 0 && (val >> 29) != 0)
		fatal("overflow in constant 0x%lux\n", val);
	Bputc(bout, (val>>24) | 0xC0);
	Bputc(bout, val>>16);
	Bputc(bout, val>>8);
	Bputc(bout, val);
}

void
disword(long w)
{
	Bputc(bout, w >> 24);
	Bputc(bout, w >> 16);
	Bputc(bout, w >> 8);
	Bputc(bout, w);
}

void
disdata(int kind, long n)
{
	if(n < DMAX && n != 0)
		Bputc(bout, DBYTE(kind, n));
	else{
		Bputc(bout, DBYTE(kind, 0));
		discon(n);
	}
}

#define	NAMELEN	64

void
dismod(Decl *m)
{
	char name[8*NAMELEN];
	vlong fileoff;

	fileoff = Boffset(bout);
	strncpy(name, m->sym->name, NAMELEN);
	name[NAMELEN-1] = '\0';
	Bwrite(bout, name, strlen(name)+1);
	for(m = m->ty->tof->ids; m != nil; m = m->next){
		switch(m->store){
		case Dglobal:
			discon(-1);
			discon(-1);
			disword(sign(m));
			Bprint(bout, ".mp");
			Bputc(bout, '\0');
			break;
		case Dfn:
if(debug['v']) print("Dfn: %s %d %p\n", m->sym->name, m->refs, m);
			discon(m->pc->pc);
			discon(m->desc->id);
			disword(sign(m));
			if(m->dot->ty->kind == Tadt)
				Bprint(bout, "%s.", m->dot->sym->name);
			Bprint(bout, "%s", m->sym->name);
			Bputc(bout, '\0');
			break;
		default:
			fatal("unknown kind %K in dismod", m);
			break;
		}
	}
	if(debug['s'])
		print("%lld linkage bytes start %lld\n", Boffset(bout) - fileoff, fileoff);
}

void
dispath(void)
{
	char name[8*NAMELEN], *sp;

	sp = srcpath(name, 8*NAMELEN);
	Bwrite(bout, sp, strlen(sp)+1);
}

/*
 * The digests of the signatures, for a loader that compares them: a
 * count, then SIGDLEN bytes for each entry of the link section in its
 * order and each entry of each import table in theirs (dismod's and
 * disldt's loops).  It follows the source path, the last thing a
 * loader that knows nothing of it reads, so such a loader still takes
 * the module.
 */
void
dissigs(Decl *m, Decl *ds)
{
	int pass, n;
	Decl *d, *id;

	n = 0;
	for(pass = 0; pass < 2; pass++){
		if(pass)
			discon(n);
		for(id = m->ty->tof->ids; id != nil; id = id->next){
			if(pass)
				Bwrite(bout, signdigest(id), SIGDLEN);
			else
				n++;
		}
		for(d = ds; d != nil; d = d->next){
			if(d->store != Dglobal || d->init == nil)
				continue;
			for(id = d->init->decl->ty->ids; id != nil; id = id->next){
				if(!ldtentry(d->init->decl, id))
					continue;
				if(pass)
					Bwrite(bout, signdigest(id), SIGDLEN);
				else
					n++;
			}
		}
	}
}

/*
 * The text of a variable's type, as much of it as says how a value of
 * it lies in memory and what each part is: for telling whether another
 * version of the module has the same (relink(1)).  An adt is written
 * out once and then by its number; a module type is its name, as what a
 * loaded module is used for is in the import tables.
 */
static	char*	vbuf;
static	int	nvbuf;
static	int	avbuf;
static	Decl**	vadts;
static	int	nvadts;
static	int	avadts;

static void
vput(char *s)
{
	int n;

	n = strlen(s);
	if(nvbuf+n+1 > avbuf){
		avbuf = 2*(nvbuf+n+1);
		vbuf = reallocmem(vbuf, avbuf);
	}
	strcpy(vbuf+nvbuf, s);
	nvbuf += n;
}

static	void	vtype(Type*);

/* the adts the text put is of: 2*place in the table, and 1 if it has one in it, not a ref to one */
static	int*	vment;
static	int	nvment;
static	int	avment;

static void
vfields(Decl *id, int store)
{
	vput("(");
	for(; id != nil; id = id->next){
		if(id->store != store)
			continue;
		if(id->sym != nil && id->sym->name != nil)
			vput(id->sym->name);
		vput(":");
		vtype(id->ty);
		vput(",");
	}
	vput(")");
}

/* an adt is put by its name, and is in the table of them: what it is now is said there */
static void
vadt(Decl *d, int isref)
{
	char buf[32];
	int i, n;

	if(d->vnum == 0){
		if(nvadts == avadts){
			avadts = 2*avadts+16;
			vadts = reallocmem(vadts, avadts*sizeof(Decl*));
		}
		vadts[nvadts++] = d;
		d->vnum = nvadts;
	}
	vput("a");
	vput(d->sym->name);
	n = 2*(d->vnum-1) + !isref;
	for(i = 0; i < nvment; i++)
		if(vment[i] == n)
			break;
	if(i == nvment){
		if(nvment == avment){
			avment = 2*avment+16;
			vment = reallocmem(vment, avment*sizeof(int));
		}
		vment[nvment++] = n;
	}
	/* two of a name in one text are told apart */
	seprint(buf, buf+sizeof(buf), "@%d", i);
	vput(buf);
}

static void
vbegin(void)
{
	nvbuf = 0;
	nvment = 0;
}

/* what has been put, or its digest, and the adts that is of */
static void
vend(int brief)
{
	uchar dig[SHA256dlen];
	int i;

	if(brief){
		sha256((uchar*)vbuf, nvbuf, dig, nil);
		Bwrite(bout, dig, VDIGLEN);
	}else
		Bwrite(bout, vbuf, nvbuf+1);
	discon(nvment);
	for(i = 0; i < nvment; i++)
		discon(vment[i]);
}

/* the fields of an adt, or of one of its tags: where each is and its type */
static void
vadtfields(Decl *ids)
{
	Decl *id;
	int n;

	n = 0;
	for(id = ids; id != nil; id = id->next)
		if(id->store == Dfield)
			n++;
	discon(n);
	for(id = ids; id != nil; id = id->next){
		if(id->store != Dfield)
			continue;
		if(id->sym != nil && id->sym->name != nil)
			Bwrite(bout, id->sym->name, strlen(id->sym->name));
		Bputc(bout, 0);
		discon(id->offset);
		discon(id->ty->size);
		vbegin();
		vtype(id->ty);
		vend(0);
	}
}

static void
vadtone(Decl *d, Type *t)
{
	Bwrite(bout, d->sym->name, strlen(d->sym->name)+1);
	discon(t->decl->refto != nil && t->decl->refto->desc->used? t->decl->refto->desc->id: -1);
	discon(t->size);
	vadtfields(t->ids);
}

/*
 * Every adt there was in those texts, and in these: its name, the
 * descriptor of what a ref to it is to, its size, its fields, and the
 * same of each of its tags.  There are more as they are put: a zero byte
 * is after the last, and a one before each.
 */
static void
disadts(void)
{
	Decl *d, *tg;
	int i, n;

	for(i = 0; i < nvadts; i++){
		d = vadts[i];
		discon(1);
		vadtone(d, d->ty);
		n = 0;
		for(tg = d->ty->tags; tg != nil; tg = tg->next)
			n++;
		discon(n);
		for(tg = d->ty->tags; tg != nil; tg = tg->next)
			vadtone(tg, tg->ty->kind == Tref? tg->ty->tof: tg->ty);
	}
	discon(0);
	nvadts = 0;
}

static void
vtype(Type *t)
{
	char buf[32];
	Decl *d;

	if(t == nil){
		vput("0");
		return;
	}
	if(t->kind == Tadtpick && t->decl != nil && t->decl->dot != nil)
		t = t->decl->dot->ty;
	d = t->decl;
	switch(t->kind){
	default:
		vput("?");
		break;
	case Tnone:
		vput("n");
		break;
	case Tany:
		vput("N");
		break;
	case Tint:
		vput("i");
		break;
	case Tbig:
		vput("B");
		break;
	case Tbyte:
		vput("b");
		break;
	case Treal:
		vput("f");
		break;
	case Tstring:
		vput("s");
		break;
	case Tpoly:
		vput("P");
		break;
	case Tfix:
		seprint(buf, buf+sizeof(buf), "x%g", t->val->rval);
		vput(buf);
		break;
	case Tfn:
		vput("F");
		vfields(t->ids, Darg);
		vtype(t->tof);
		break;
	case Tarray:
		vput("A");
		vtype(t->tof);
		break;
	case Tlist:
		vput("L");
		vtype(t->tof);
		break;
	case Tchan:
		vput("C");
		vtype(t->tof);
		break;
	case Tref:
		vput("R");
		t = t->tof;
		if(t != nil && t->kind == Tadtpick && t->decl != nil && t->decl->dot != nil)
			t = t->decl->dot->ty;
		if(t != nil && t->kind == Tadt)
			vadt(t->decl, 1);
		else
			vtype(t);
		break;
	case Ttuple:
	case Texception:
		vput("t");
		vfields(t->ids, Dfield);
		break;
	case Tmodule:
		vput("m");
		if(d != nil)
			vput(d->sym->name);
		break;
	case Tadt:
		vadt(d, 0);
		break;
	}
}

/*
 * The module's variables, each a name, its offset and size in the data
 * and its type's text; and its functions,
 * each a name and where it begins.  A count goes before each.
 */
void
disvars(Decl *ids, Decl **fns, int nfns)
{
	Decl *id;
	int i, n;

	n = 0;
	for(id = ids; id != nil; id = id->next)
		if(id->store == Dglobal && isvis(id))
			n++;
	discon(n);
	for(id = ids; id != nil; id = id->next){
		if(id->store != Dglobal || !isvis(id))
			continue;
		Bwrite(bout, id->sym->name, strlen(id->sym->name)+1);
		discon(id->offset);
		discon(id->ty->size);
		vbegin();
		vtype(id->ty);
		vend(0);
	}
	discon(nfns);
	for(i = 0; i < nfns; i++){
		id = fns[i];
		if(id->dot != nil && id->dot->ty->kind == Tadt){
			Bwrite(bout, id->dot->sym->name, strlen(id->dot->sym->name));
			Bputc(bout, '.');
		}
		Bwrite(bout, id->sym->name, strlen(id->sym->name)+1);
		discon(id->pc->pc);
	}
}

static int
unsaid(Inst *in)
{
	if(in->mod == nil || in->mod->kind != Tmodule)	/* a function by reference: no call by place */
		return 0;
	switch(in->op){
	case IMFRAME:
		return in->sm != Amp;
	case IMCALL:
	case IMSPAWN:
		return in->dm != Amp;
	}
	return 0;
}

/*
 * For each of those functions the digest of its type and of its frame's:
 * where each argument, local and temporary is, and of what type.  A call
 * can go on in another version only if what it holds is what that takes it for.
 */
void
disfns(Decl **fns, int nfns, Decl *ldts, Inst *inst)
{
	char buf[32];
	Decl *id, *ids;
	Teq *eq;
	Inst *in;
	int i, j, n;

	discon(nfns);
	for(i = 0; i < nfns; i++){
		vbegin();
		vtype(fns[i]->ty);
		vend(1);
		vbegin();
		ids = fns[i]->ty->ids;
		for(j = 0; j < 2; j++){
			for(id = ids; id != nil; id = id->next){
				seprint(buf, buf+sizeof(buf), "%ld:", id->offset);
				vput(buf);
				vtype(id->ty);
				vput(",");
			}
			ids = fns[i]->locals;
		}
		vend(1);
		discon(fns[i]->desc != nil ? fns[i]->desc->id : -1);	/* the type of that */
	}

	/* and what each import list is of: the module type's name */
	n = 0;
	for(id = ldts; id != nil; id = id->next)
		if(id->store == Dglobal && id->init != nil)
			n++;
	discon(n);
	for(id = ldts; id != nil; id = id->next){
		if(id->store != Dglobal || id->init == nil)
			continue;
		ids = id->init->decl;
		Bwrite(bout, ids->sym->name, strlen(ids->sym->name)+1);
	}

	/*
	 * and the module types whose modules may be had from another module,
	 * or given to one: they are called by their place in the whole of
	 * the type, which is then the same for both.  Of each, its name, and
	 * the digest of that
	 */
	n = 0;
	for(eq = modclass(); eq != nil; eq = eq->eq)
		if(eq->ty->tof->linkall)
			n++;
	discon(n);
	for(eq = modclass(); eq != nil; eq = eq->eq){
		if(!eq->ty->tof->linkall)
			continue;
		id = eq->ty->tof->decl;
		Bwrite(bout, id->sym->name, strlen(id->sym->name)+1);
		vbegin();
		for(id = eq->ty->tof->ids; id != nil; id = id->next){
			vput(id->sym->name);
			vput(":");
			vtype(id->ty);
			vput(",");
		}
		vend(1);
	}

	/*
	 * and each instruction of a call by a module that is not in a
	 * variable, which says: where it is, and its import list, counted
	 * from 1; 0 if nothing loads its type here
	 */
	n = 0;
	for(in = inst; in != nil; in = in->next)
		if(unsaid(in))
			n++;
	discon(n);
	for(in = inst; in != nil; in = in->next){
		if(!unsaid(in))
			continue;
		discon(in->pc);
		i = 1;
		for(id = ldts; id != nil; id = id->next){
			if(id->store != Dglobal || id->init == nil)
				continue;
			if(id->init->decl == in->mod->tof->decl)
				break;
			i++;
		}
		discon(id != nil ? i : 0);
	}

	disadts();
}

void
disentry(Decl *e)
{
	if(e == nil){
		discon(-1);
		discon(-1);
		return;
	}
	discon(e->pc->pc);
	discon(e->desc->id);
}

void
disdesc(Desc *d)
{
	vlong fileoff;

	fileoff = Boffset(bout);
	for(; d != nil; d = d->next){
		discon(d->id);
		discon(d->size);
		discon(d->nmap);
		Bwrite(bout, d->map, d->nmap);
	}
	if(debug['s'])
		print("%lld type descriptor bytes start %lld\n", Boffset(bout) - fileoff, fileoff);
}

void
disvar(long size, Decl *d)
{
	vlong fileoff;

	fileoff = Boffset(bout);
	USED(size);

	lastkind = -1;
	ncached = 0;
	ndatum = 0;

	for(; d != nil; d = d->next)
		if(d->store == Dglobal && d->init != nil)
			disdatum(d->offset, d->init);

	disflush(-1, -1, 0);

	Bputc(bout, 0);

	if(debug['s'])
		print("%lld data bytes start %lld\n", Boffset(bout) - fileoff, fileoff);
}

/*
 * is id an entry of the link table ldt?
 * the tagged entries addiface puts in an interface are
 * implemented only by this module; only $self links them.
 */
int
ldtentry(Decl *ldt, Decl *id)
{
	return id->tag == 0 || ldt == selfldt;
}

void
disldt(long size, Decl *ds)
{
	int m;
	Decl *d, *id;
	Sym *s;
	Node *n;

	if(0){
		discon(size);
		disvar(size, ds);
		return;
	}

	m = 0;
	for(d = ds; d != nil; d = d->next)
		if(d->store == Dglobal && d->init != nil)
			m++;
	discon(m);
	for(d = ds; d != nil; d = d->next){
		if(d->store == Dglobal && d->init != nil){
			n = d->init;
			if(n->ty->kind != Tiface)
				nerror(n, "disldt: not Tiface");
			m = 0;
			for(id = n->decl->ty->ids; id != nil; id = id->next)
				if(ldtentry(n->decl, id))
					m++;
			discon(m);
			for(id = n->decl->ty->ids; id != nil; id = id->next){
				if(!ldtentry(n->decl, id))
					continue;
				disword(sign(id));
				if(id->dot->ty->kind == Tadt){
					s = id->dot->sym;
					Bprint(bout, "%s", s->name);
					Bputc(bout, '.');
				}
				s = id->sym;
				Bprint(bout, "%s", s->name);
				Bputc(bout, 0);
			}
		}
	}
	discon(0);
}

static void
disdatum(long offset, Node *n)
{
	Node *elem, *wild;
	Case *c;
	Label *lab;
	Decl *id;
	Sym *s;
	long e, last, esz;
	int i;

	switch(n->ty->kind){
	case Tbyte:
		disbyte(offset, n->val);
		break;
	case Tint:
	case Tfix:
		disint(offset, n->val);
		break;
	case Tbig:
		disbig(offset, n->val);
		break;
	case Tstring:
		disstring(offset, n->decl->sym);
		break;
	case Treal:
		disreal(offset, n->rval);
		break;
	case Tadt:
	case Tadtpick:
	case Ttuple:
		id = n->ty->ids;
		for(n = n->left; n != nil; n = n->right){
			disdatum(offset + id->offset, n->left);
			id = id->next;
		}
		break;
	case Tany:
		break;
	case Tcase:
		c = n->ty->cse;
		disint(offset, c->nlab);
		offset += IBY2WD;
		for(i = 0; i < c->nlab; i++){
			lab = &c->labs[i];
			disint(offset, lab->start->val);
			offset += IBY2WD;
			disint(offset, lab->stop->val+1);
			offset += IBY2WD;
			disint(offset, lab->inst->pc);
			offset += IBY2WD;
		}
		disint(offset, c->iwild ? c->iwild->pc : -1);
		break;
	case Tcasel:
		c = n->ty->cse;
		disint(offset, c->nlab);
		offset += 2*IBY2WD;
		for(i = 0; i < c->nlab; i++){
			lab = &c->labs[i];
			disbig(offset, lab->start->val);
			offset += IBY2LG;
			disbig(offset, lab->stop->val+1);
			offset += IBY2LG;
			disint(offset, lab->inst->pc);
			offset += 2*IBY2WD;
		}
		disint(offset, c->iwild ? c->iwild->pc : -1);
		break;
	case Tcasec:
		c = n->ty->cse;
		disint(offset, c->nlab);
		offset += IBY2WD;
		for(i = 0; i < c->nlab; i++){
			lab = &c->labs[i];
			disstring(offset, lab->start->decl->sym);
			offset += IBY2WD;
			if(lab->stop != lab->start)
				disstring(offset, lab->stop->decl->sym);
			offset += IBY2WD;
			disint(offset, lab->inst->pc);
			offset += IBY2WD;
		}
		disint(offset, c->iwild ? c->iwild->pc : -1);
		break;
	case Tgoto:
		c = n->ty->cse;
		disint(offset, n->ty->size/IBY2WD-1);
		offset += IBY2WD;
		for(i = 0; i < c->nlab; i++){
			disint(offset, c->labs[i].inst->pc);
			offset += IBY2WD;
		}
		if(c->iwild != nil)
			disint(offset, c->iwild->pc);
		break;
	case Tarray:
		disflush(-1, -1, 0);
		disdata(DEFA, 1);		/* 1 is ignored */
		discon(offset);
		disword(n->ty->tof->decl->desc->id);
		disword(n->left->val);

		if(n->right == nil)
			break;

		disdata(DIND, 1);		/* 1 is ignored */
		discon(offset);
		disword(0);

		c = n->right->ty->cse;
		wild = nil;
		if(c->wild != nil)
			wild = c->wild->right;
		last = 0;
		esz = n->ty->tof->size;
		for(i = 0; i < c->nlab; i++){
			e = c->labs[i].start->val;
			if(wild != nil){
				for(; last < e; last++)
					disdatum(esz * last, wild);
			}
			last = e;
			e = c->labs[i].stop->val;
			elem = c->labs[i].node->right;
			for(; last <= e; last++)
				disdatum(esz * last, elem);
		}
		if(wild != nil)
			for(e = n->left->val; last < e; last++)
				disdatum(esz * last, wild);

		disflush(-1, -1, 0);
		disdata(DAPOP, 1);		/* 1 is ignored */
		discon(0);

		break;
	case Tiface:
		disint(offset, n->val);
		offset += IBY2WD;
		for(id = n->decl->ty->ids; id != nil; id = id->next){
			offset = align(offset, IBY2WD);
			disint(offset, sign(id));
			offset += IBY2WD;

			if(id->dot->ty->kind == Tadt){
				s = id->dot->sym;
				disbytes(offset, s->name, s->len);
				offset += s->len;
				disbyte(offset, '.');
				offset++;
			}
			s = id->sym;
			disbytes(offset, s->name, s->len);
			offset += s->len;
			disbyte(offset, 0);
			offset++;
		}
		break;
	default:
		nerror(n, "can't dis global %n", n);
		break;
	}
}

void
disexc(Except *es)
{
	int i, n;
	Decl *d;
	Except *e;
	Case *c;
	Label *lab;

	n = 0;
	for(e = es; e != nil; e = e->next)
		if(e->p1->reach || e->p2->reach)
			n++;
	discon(n);
	for(e = es; e != nil; e = e->next){
		if(!e->p1->reach && !e->p2->reach)
			continue;
		c = e->c;
		discon(e->d->offset);
		discon(getpc(e->p1));
		discon(getpc(e->p2));
		if(e->desc)
			discon(e->desc->id);
		else
			discon(-1);
		discon(c->nlab|(e->ne<<16));
		for(i = 0; i < c->nlab; i++){
			lab = &c->labs[i];
			d = lab->start->decl;
			if(lab->start->ty->kind == Texception)
				d = d->init->decl;
			Bprint(bout, "%s", d->sym->name);
			Bputc(bout, '\0');
			discon(lab->inst->pc);
		}
		if(c->iwild == nil)
			discon(-1);
		else
			discon(c->iwild->pc);
	}
	discon(0);
}

static void
disbyte(long off, int v)
{
	disflush(DEFB, off, 1);
	cache[ncached++] = v;
	ndatum++;
}

static void
disbytes(long off, void *v, int n)
{
	disflush(DEFB, off, n);
	memmove(&cache[ncached], v, n);
	ncached += n;
	ndatum += n;
}

static void
disint(long off, long v)
{
	disflush(DEFW, off, IBY2WD);
	cache[ncached++] = v >> 24;
	cache[ncached++] = v >> 16;
	cache[ncached++] = v >> 8;
	cache[ncached++] = v;
	ndatum++;
}

static void
disbig(long off, Long v)
{
	ulong iv;

	disflush(DEFL, off, IBY2LG);
	iv = v >> 32;
	cache[ncached++] = iv >> 24;
	cache[ncached++] = iv >> 16;
	cache[ncached++] = iv >> 8;
	cache[ncached++] = iv;
	iv = v;
	cache[ncached++] = iv >> 24;
	cache[ncached++] = iv >> 16;
	cache[ncached++] = iv >> 8;
	cache[ncached++] = iv;
	ndatum++;
}

static void
disreal(long off, Real v)
{
	ulong bv[2];
	ulong iv;

	disflush(DEFF, off, IBY2LG);
	dtocanon(v, bv);
	iv = bv[0];
	cache[ncached++] = iv >> 24;
	cache[ncached++] = iv >> 16;
	cache[ncached++] = iv >> 8;
	cache[ncached++] = iv;
	iv = bv[1];
	cache[ncached++] = iv >> 24;
	cache[ncached++] = iv >> 16;
	cache[ncached++] = iv >> 8;
	cache[ncached++] = iv;
	ndatum++;
}

static void
disstring(long offset, Sym *sym)
{
	disflush(-1, -1, 0);
	disdata(DEFS, sym->len);
	discon(offset);
	Bwrite(bout, sym->name, sym->len);
}

static void
disflush(int kind, long off, long size)
{
	if(kind != lastkind || off != lastoff){
		if(lastkind != -1 && ncached){
			disdata(lastkind, ndatum);
			discon(startoff);
			Bwrite(bout, cache, ncached);
		}
		startoff = off;
		lastkind = kind;
		ncached = 0;
		ndatum = 0;
	}
	lastoff = off + size;
	while(kind >= 0 && ncached + size >= lencache){
		lencache = ncached+1024;
		cache = reallocmem(cache, lencache);
	}
}

static int dismode[Aend] = {
	/* Aimm */	AIMM,
	/* Amp */	AMP,
	/* Ampind */	AMP|AIND,
	/* Afp */	AFP,
	/* Afpind */	AFP|AIND,
	/* Apc */	AIMM,
	/* Adesc */	AIMM,
	/* Aoff */	AIMM,
	/* Anoff */	AIMM,
	/* Aerr */	AXXX,
	/* Anone */	AXXX,
	/* Aldt */	AIMM,
};

static int disregmode[Aend] = {
	/* Aimm */	AXIMM,
	/* Amp */	AXINM,
	/* Ampind */	AXNON,
	/* Afp */	AXINF,
	/* Afpind */	AXNON,
	/* Apc */	AXIMM,
	/* Adesc */	AXIMM,
	/* Aoff */	AXIMM,
	/* Anoff */	AXIMM,
	/* Aerr */	AXNON,
	/* Anone */	AXNON,
	/* Aldt */	AXIMM,
};

enum
{
	MAXCON	= 4,
	MAXADDR	= 2*MAXCON,
	MAXINST	= 3*MAXADDR+2,
	NIBUF	= 1024
};

static	uchar	*ibuf;
static	int	nibuf;

void
disinst(Inst *in)
{
	vlong fileoff;

	fileoff = Boffset(bout);
	ibuf = allocmem(NIBUF);
	nibuf = 0;
	for(; in != nil; in = in->next){
		if(in->op == INOOP)
			continue;
		if(nibuf >= NIBUF-MAXINST){
			Bwrite(bout, ibuf, nibuf);
			nibuf = 0;
		}
		ibuf[nibuf++] = in->op;
		ibuf[nibuf++] = SRC(dismode[in->sm]) | DST(dismode[in->dm]) | disregmode[in->mm];
		if(in->mm != Anone)
			disaddr(in->mm, &in->m);
		if(in->sm != Anone)
			disaddr(in->sm, &in->s);
		if(in->dm != Anone)
			disaddr(in->dm, &in->d);
	}
	if(nibuf > 0)
		Bwrite(bout, ibuf, nibuf);
	free(ibuf);
	ibuf = nil;

	if(debug['s'])
		print("%lld instruction bytes start %lld\n", Boffset(bout) - fileoff, fileoff);
}

void
disaddr(int m, Addr *a)
{
	long val;

	val = 0;
	switch(m){
	case Anone:
	case Aerr:
	default:
		break;
	case Aimm:
	case Apc:
	case Adesc:
		val = a->offset;
		break;
	case Aoff:
		val = a->decl->iface->offset;
		break;
	case Anoff:
		val = -(a->decl->iface->offset+1);
		break;
	case Afp:
	case Amp:
	case Aldt:
		val = a->reg;
		break;
	case Afpind:
	case Ampind:
		disbcon(a->reg);
		val = a->offset;
		break;
	}
	disbcon(val);
}

void
disbcon(long val)
{
	if(val >= -64 && val <= 63){
		ibuf[nibuf++] = val & ~0x80;
		return;
	}
	if(val >= -8192 && val <= 8191){
		ibuf[nibuf++] = val>>8 & ~0xC0 | 0x80;
		ibuf[nibuf++] = val;
		return;
	}
	if(val < 0 && ((val >> 29) & 7) != 7
	|| val > 0 && (val >> 29) != 0)
		fatal("overflow in constant 16r%lux", val);
	ibuf[nibuf++] = val>>24 | 0xC0;
	ibuf[nibuf++] = val>>16;
	ibuf[nibuf++] = val>>8;
	ibuf[nibuf++] = val;
}
