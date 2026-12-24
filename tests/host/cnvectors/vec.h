/*
 * tests/host/cnvectors/vec.h: the lines of crypto-notes' standards note,
 * as its own files and generators (tools/random) write them, for the
 * tests that read them directly:
 *
 *	op arg ... => result ...
 *
 * An argument is octets (x and hex digits, x alone for none), a
 * decimal number, bits (b and digits) or the word fail.  Lines that
 * begin with # are comments.
 */
enum { Vbytes, Vnum, Vfail, Vbits, Maxtok = 24 };

typedef struct Tok Tok;
struct Tok {
	int	kind;
	uchar	*p;	/* Vbytes: the octets; Vbits: a byte a bit */
	int	n;
	vlong	v;	/* Vnum */
};

typedef struct Line Line;
struct Line {
	char	*op;
	Tok	a[Maxtok];	/* before => */
	int	na;
	Tok	r[Maxtok];	/* after */
	int	nr;
};

static int vfails, vchecks, vcases, vskipped, vlineno;
static char *vop = "";

static void
vfail(char *what)
{
	vfails++;
	if(vfails <= 25)
		printf("FAIL: line %d: %s: %s\n", vlineno, vop, what);
}

static void
vis(int ok, char *what)
{
	vchecks++;
	if(!ok)
		vfail(what);
}

static void
vsame(const uchar *got, int ngot, Tok *want, char *what)
{
	vchecks++;
	if(want->kind != Vbytes || want->n != ngot || memcmp(got, want->p, ngot) != 0)
		vfail(what);
}

static int
vhexval(int c)
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

static int
vtok(char *w, Tok *t)
{
	int i, n, h, l;
	char *e;

	memset(t, 0, sizeof *t);
	if(strcmp(w, "fail") == 0){
		t->kind = Vfail;
		return 0;
	}
	if(w[0] == 'x'){
		n = strlen(w+1);
		if(n & 1)
			return -1;
		t->kind = Vbytes;
		t->n = n/2;
		t->p = malloc(n/2 + 1);
		for(i = 0; i < n/2; i++){
			h = vhexval(w[1+2*i]);
			l = vhexval(w[2+2*i]);
			if(h < 0 || l < 0)
				return -1;
			t->p[i] = h<<4 | l;
		}
		return 0;
	}
	if(w[0] == 'b' && (w[1] == 0 || w[1] == '0' || w[1] == '1')){
		n = strlen(w+1);
		t->kind = Vbits;
		t->n = n;
		t->p = malloc(n + 1);
		for(i = 0; i < n; i++)
			t->p[i] = w[1+i] - '0';
		return 0;
	}
	t->kind = Vnum;
	t->v = strtoll(w, &e, 10);
	if(e == w || *e != 0)
		return -1;
	return 0;
}

/* the next case of f, or 0 at its end; a line that is none is skipped */
static int
vread(FILE *f, Line *l, char *buf, int nbuf)
{
	char *w;
	int i, after, bad;

	for(i = 0; i < l->na; i++)
		free(l->a[i].p);
	for(i = 0; i < l->nr; i++)
		free(l->r[i].p);
	l->na = l->nr = 0;
	for(;;){
		if(fgets(buf, nbuf, f) == nil)
			return 0;
		vlineno++;
		if(buf[0] == '#' || strstr(buf, "=>") == nil)
			continue;
		l->op = strtok(buf, " \n");
		if(l->op == nil)
			continue;
		after = bad = 0;
		while((w = strtok(nil, " \n")) != nil){
			if(strcmp(w, "=>") == 0){
				after = 1;
				continue;
			}
			if(l->na >= Maxtok || l->nr >= Maxtok){
				bad = 1;
				break;
			}
			if(vtok(w, after ? &l->r[l->nr] : &l->a[l->na]) < 0)
				bad = 1;
			if(after)
				l->nr++;
			else
				l->na++;
		}
		vop = l->op;
		if(!bad)
			return 1;
		/* numbers too long for this reader, and such: not a case for it */
		for(i = 0; i < l->na; i++)
			free(l->a[i].p);
		for(i = 0; i < l->nr; i++)
			free(l->r[i].p);
		l->na = l->nr = 0;
	}
}

#define ISB(t, len)	((t).kind == Vbytes && (t).n == (len))
