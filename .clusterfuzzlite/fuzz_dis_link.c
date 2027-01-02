/*
 * Fuzzing the check of types when one module is linked to another
 * (libinterp/link.c's linkm, by linkmod), the check that stands between
 * a module and a function it would call with a frame of the wrong shape.
 *
 * An input is two module files and what to do with them:
 *
 *	byte 0		1: strictlink; 2: make the module's data too;
 *			4: first, every import is made one the first module
 *			has, so that what a change does decides the link
 *	byte 1		how many changes follow the modules
 *	bytes 2-4	the length of the first, the one called, low byte first
 *	then the first, the second (which imports), and four bytes a change
 *
 * Both are read by the parser as it is.  Two files taken at random have
 * no name in common, so a change makes an import of the second name an
 * export of the first, with its 32-bit signature, and then its digest is
 * the same, or differs by one bit, or is not there, in one or the other:
 * signatures alike and types not is what the digests are for, and a file
 * made to be so (tests/host/link_digest) is found in a second.
 *
 * What must come of it is worked out here, from linkm's rule and not its
 * code: an import is linked if the first export of its name has its
 * signature, and its digest if both have one, or either has none and
 * strictlink is not set; and then to that export's code and frame.  One
 * that is not, and links, or the other way, is a failure.  So is a
 * reference to a module lost or given back twice.
 */
#define DISLINK
#include "fuzz_dis_parser.c"

extern int	strictlink;
char exHeap[] = "out of memory: heap";

int
snprint(char *s, int n, char *fmt, ...)
{
	USED(fmt);
	if(n > 0)
		s[0] = 0;
	return 0;
}

Heap*
nheapok(int n)
{
	return nheap(n);
}

void
newmp(void *dst, void *src, Type *t)
{
	void **w;
	int i, bit;

	memmove(dst, src, t->size);
	w = dst;
	for(i = 0; i < t->np; i++, w += 8)
		for(bit = 0; bit < 8; bit++)
			if((t->map[i] & (0x80>>bit)) && w[bit] != H)
				D2H(w[bit])->ref++;
}

static void
bad(char *what, Module *m, Import *i)
{
	fprintf(stderr, "link oracle: %s: %s->%s, signature %x, strictlink %d\n",
		what, m->name, i != nil? i->name: "", i != nil? (unsigned)i->sig: 0, strictlink);
	abort();
}

/* the export i is to be linked to, or nil */
static Link*
expected(Module *m, Import *i)
{
	Link *l;
	int k;

	for(l = m->ext; l->name != nil; l++)
		if(strcmp(l->name, i->name) == 0)
			break;
	if(l->name == nil || l->sig != i->sig)
		return nil;
	if(l->dig == nil || i->dig == nil)
		return strictlink? nil: l;
	for(k = 0; k < SIGDLEN; k++)
		if(l->dig[k] != i->dig[k])
			return nil;
	return l;
}

enum
{
	Maxkept	= 256,	/* digests made by changes, for as long as the input */
};
static uchar	kept[Maxkept][SIGDLEN];

static void
change(Module *m, Module *u, const uint8_t *c, int k)
{
	Import *i;
	Link *l;
	int n, nl, ni;

	for(nl = 0; m->ext[nl].name != nil; nl++)
		;
	for(n = 0; u->ldt[n] != nil; n++)
		;
	if(nl == 0 || n == 0)
		return;
	l = &m->ext[c[0] % nl];
	i = u->ldt[(c[1]>>4) % n];
	for(ni = 0; i[ni].name != nil; ni++)
		;
	if(ni == 0)
		return;
	i = &i[(c[1]&15) % ni];
	free(i->name);
	i->name = strdup(l->name);
	if(i->name == nil)
		abort();
	i->sig = l->sig;
	if(l->dig != nil)
		memmove(kept[k], l->dig, SIGDLEN);
	else
		memset(kept[k], 0, SIGDLEN);
	i->dig = kept[k];
	switch(c[2] & 7){
	case 0:	/* the type it is */
		break;
	case 1:
	case 2:
	case 3:	/* another, its signature the same */
		kept[k][c[3]>>3] ^= 1<<(c[3]&7);
		break;
	case 4:
		i->dig = nil;
		break;
	case 5:
		l->dig = nil;
		break;
	case 6:	/* the digest right and the signature not */
		i->sig ^= 1<<(c[3]&31);
		break;
	case 7:
		l->dig = nil;
		i->dig = nil;
		break;
	}
}

static void
allsame(Module *m, Module *u)
{
	Import **t, *i;
	Link *l;

	if(m->ext[0].name == nil)
		return;
	l = m->ext;
	for(t = u->ldt; *t != nil; t++)
		for(i = *t; i->name != nil; i++){
			free(i->name);
			i->name = strdup(l->name);
			if(i->name == nil)
				abort();
			i->sig = l->sig;
			i->dig = l->dig;
			if((++l)->name == nil)
				l = m->ext;
		}
}

static Module*
parse(const uint8_t *data, size_t size, char *path)
{
	uchar *copy;
	Module *volatile m;
	Module *volatile building;
	Dir dir;

	copy = malloc(size+1);
	if(copy == nil)
		return nil;
	memmove(copy, data, size);
	memset(&dir, 0, sizeof(dir));
	m = nil;
	building = nil;
	parsing = 1;
	if(setjmp(parseerror) == 0)
		m = parsemod(path, copy, size, &dir, &building, nil, nil);
	else if(building != nil)
		parsefail(building);
	parsing = 0;
	free(copy);
	return m;
}

/* relink.c's, which is not here: nothing is being replaced */
int
relinkold(void *a)
{
	USED(a);
	return 0;
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	Module *m, *u;
	Modlink *ml;
	Import *i;
	Link *l;
	size_t n;
	int k, nc, ref, mkmp, same, no;
	const uint8_t *c;

	if(size < 5 || size >= 4*1024*1024)
		return 0;
	strictlink = data[0] & 1;
	mkmp = (data[0]>>1) & 1;
	same = (data[0]>>2) & 1;
	nc = data[1];
	n = data[2] | data[3]<<8 | data[4]<<16;
	data += 5;
	size -= 5;
	if(size < (size_t)nc*4 || n > size-nc*4)
		return 0;
	c = data+size-nc*4;
	m = parse(data, n, "/called.dis");
	if(m == nil)
		return 0;
	u = parse(data+n, size-nc*4-n, "/caller.dis");
	if(u == nil){
		unload(m);
		return 0;
	}
	if(m->ext != nil && u->ldt != nil){
		if(same)
			allsame(m, u);
		for(k = 0; k < nc; k++)
			change(m, u, c+4*k, k);
		for(k = 0; u->ldt[k] != nil; k++){
			no = 0;
			for(i = u->ldt[k]; i->name != nil; i++)
				if(expected(m, i) == nil)
					no++;
			ref = m->ref;
			m->ref++;	/* linkmod's, as iload has it of readmod */
			parsing = 1;
			if(setjmp(parseerror) != 0)
				bad("raised", m, nil);
			ml = linkmod(m, u->ldt[k], mkmp);
			parsing = 0;
			if(ml == H){
				if(no == 0)
					bad("refused, and every type is the same", m, u->ldt[k]);
				if(m->ref != ref)
					bad("the module's count is wrong after a refusal", m, nil);
				continue;
			}
			for(i = u->ldt[k]; i->name != nil; i++){
				l = expected(m, i);
				if(l == nil)
					bad("linked, and the types differ", m, i);
				if(ml->links[i-u->ldt[k]].u.pc != l->u.pc || ml->links[i-u->ldt[k]].frame != l->frame)
					bad("linked to another function", m, i);
			}
			if(ml->m != m || ml->nlinks != i-u->ldt[k])
				bad("not the module, or its number of links", m, nil);
			destroy(ml);
			if(m->ref != ref)
				bad("the module's count is wrong after a link", m, nil);
		}
	}
	unload(u);
	unload(m);
	return 0;
}

#ifdef STANDALONE_FUZZ_TARGET
int
main(int argc, char **argv)
{
	FILE *fp;
	uint8_t *b;
	long n;
	int i;

	for(i = 1; i < argc; i++){
		fp = fopen(argv[i], "rb");
		if(fp == NULL)
			continue;
		fseek(fp, 0, SEEK_END);
		n = ftell(fp);
		rewind(fp);
		b = malloc(n+1);
		if(b != nil && fread(b, 1, n, fp) == (size_t)n)
			LLVMFuzzerTestOneInput(b, n);
		free(b);
		fclose(fp);
	}
	return 0;
}
#endif
