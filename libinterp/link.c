#include "lib9.h"
#include "isa.h"
#include "interp.h"
#include "raise.h"
#include <kernel.h>

/*
 * Set, a link either side of which has no type digests is refused: a
 * module made before the compiler wrote them, or by something that is
 * not the compiler.  Clear, such a link is checked by the 32 bits
 * alone, as all were.  The host's owner sets it (emu -L, a write to
 * #c/strictlink), and nothing clears it while the system runs.
 */
int	strictlink;

static void
newlink(Link *l, char *fn, int sig, Type *t)
{
	int n;

	n = strlen(fn)+1;
	l->name = malloc(n);
	if(l->name == nil)
		error(exNomem);
	memmove(l->name, fn, n);
	l->sig = sig;
	l->frame = t;
	l->dig = nil;
}

/*
 * dig is the table's own, which is never freed
 */
void
runtime(Module *m, Link *l, char *fn, int sig, uchar *dig, void (*runt)(void*), Type *t)
{
	USED(m);
	newlink(l, fn, sig, t);
	l->dig = dig;
	l->u.runt = runt;
}

void
mlink(Module *m, Link* l, uchar *fn, int sig, int pc, Type *t)
{
	newlink(l, (char*)fn, sig, t);
	l->u.pc = m->prog+pc;
}

static int
linkm(Module *m, Modlink *ml, int i, Import *ldt)
{
	Link *l;
	int sig;
	char e[ERRMAX];

	sig = ldt->sig;
	for(l = m->ext; l->name; l++)
		if(strcmp(ldt->name, l->name) == 0)
			break;

	/* the loop ends on the nil-name terminator, never a nil l */
	if(l->name == nil) {
		snprint(e, sizeof(e), "link failed fn %s->%s() not implemented", m->name, ldt->name);
		goto bad;
	}
	if(l->sig != sig) {
		snprint(e, sizeof(e), "link typecheck %s->%s() %ux/%ux",
							m->name, ldt->name, l->sig, sig);
		goto bad;
	}
	/*
	 * Those 32 bits, MD5 of the type's text folded, were the whole
	 * check, and two function types that differ and fold alike are
	 * found in a second: a module declaring one and loading a module
	 * that implements the other linked, and the callee read its frame
	 * as the wrong types, a ref as an integer or an integer as a ref.
	 * The compiler now writes SHA-256 of the same text beside each,
	 * and the two are compared when both modules have them.
	 */
	if(l->dig != nil && ldt->dig != nil) {
		if(memcmp(l->dig, ldt->dig, SIGDLEN) != 0) {
			snprint(e, sizeof(e), "link typecheck %s->%s() %ux/%ux: type digests differ",
							m->name, ldt->name, l->sig, sig);
			goto bad;
		}
	}
	else if(strictlink) {
		snprint(e, sizeof(e), "link typecheck %s->%s(): %s has no type digests: rebuild it",
			m->name, ldt->name, l->dig == nil? m->name: "the module importing it");
		goto bad;
	}

	ml->links[i].u = l->u;
	ml->links[i].frame = l->frame;
	return 0;
bad:
	if(ldt->opt){
		ml->links[i].u.pc = (Inst*)(uintptr)-1;
		ml->links[i].frame = nil;	/* so calling it is a fault of the caller's */
		return 0;
	}
	/* the error reaches the caller via errstr; a console print here
	 * turns every intentional load-typecheck probe (e.g. Matrix's
	 * optional-interface discovery) into alarming noise */
	kwerrstr(e);
	return -1;
}

/* H if there is no memory for it */
static Modlink*
mklinkmodok(Module *m, int n)
{
	Heap *h;
	Modlink *ml;

	h = nheapok(sizeof(Modlink)+(n-1)*sizeof(ml->links[0]));
	if(h == nil)
		return H;
	h->t = &Tmodlink;
	Tmodlink.ref++;
	ml = H2D(Modlink*, h);
	ml->nlinks = n;
	ml->m = m;
	ml->prog = m->prog;
	ml->type = m->type;
	ml->compiled = m->compiled;
	ml->MP = H;
	ml->data = nil;
	ml->by = 0;

	return ml;
}

Modlink*
mklinkmod(Module *m, int n)
{
	Modlink *ml;

	ml = mklinkmodok(m, n);
	if(ml == H)
		error(exHeap);
	return ml;
}

Modlink*
linkmod(Module *m, Import *ldt, int mkmp)
{
	Type *t;
	Heap *h;
	int i;
	Modlink *ml;
	Import *l;

	if(m == nil)
		return H;

	for(i = 0, l = ldt; l->name != nil; i++, l++)
		;
	/*
	 * The caller's reference to m becomes the Modlink's.  With no
	 * Modlink it is given back here: raised with it kept, a module
	 * just loaded stayed loaded, with nothing to unload it, for each
	 * load made with the heap full.
	 */
	ml = mklinkmodok(m, i);
	if(ml == H){
		unload(m);
		error(exHeap);
	}

	if(mkmp){
		if(mkmp && m->origmp != H && m->ntype > 0) {
			t = m->type[0];
			h = nheap(t->size);
			h->t = t;
			t->ref++;
			ml->MP = H2D(uchar*, h);
			newmp(ml->MP, m->origmp, t);
		}
	}

	for(i = 0, l = ldt; l->name != nil; i++, l++) {
		if(linkm(m, ml, i, l) < 0){
			destroy(ml);
			return H;
		}
	}

	return ml;
}

void
destroylinks(Module *m)
{
	Link *l;

	for(l = m->ext; l->name; l++)
		free(l->name);
	free(m->ext);
}

/*
 * A handle with the first keep of ml's links and then the rest of l's n, for relink.  H if
 * the module has not one of those, or there is no memory.  self: it is
 * the module's own, about to be replaced, and has in its place a mark.
 */
Modlink*
longerlink(Modlink *ml, Import *l, int n, int keep, int self)
{
	Modlink *new;
	int i;

	new = mklinkmodok(ml->m, n);
	if(new == H)
		return H;
	ml->m->ref++;
	new->MP = ml->MP;
	if(new->MP != H){
		D2H(new->MP)->ref++;
		Setmark(D2H(new->MP));
	}
	new->data = ml->data;
	new->by = ml->by;
	memmove(new->links, ml->links, keep*sizeof(ml->links[0]));
	for(i = keep; i < n; i++)
		if(linkm(ml->m, new, i, &l[i]) < 0){
			if(!self){
				destroy(new);
				return H;
			}
			new->links[i].u.pc = (Inst*)(uintptr)-1;
			new->links[i].frame = nil;
		}
	return new;
}
