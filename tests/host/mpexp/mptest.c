/*
 * libmp's mpexp on the host, built by tests/host/mpexp_test.sh with the
 * libmp sources it needs.
 *
 *   mptest vectors.txt	known answers from Python's pow (gen.py), each
 *			also through the general path (mpexpslow), with the
 *			result aliasing each operand; random operands, the
 *			Montgomery path against the general path; timing
 *   mptest ct BITS	one exponentiation with the exponent's digits
 *			marked undefined for valgrind's memcheck (ctgrind):
 *			a branch or an address that depends on them is
 *			reported
 *   mptest ctslow BITS	the same through the general path, which the
 *			check must catch (it branches on each bit)
 *   mptest ctbase BITS	an exponentiation with the base's digits undefined
 *			(DSA's 1/k is k^(q-2)), and mpmuladdmod with all
 *			three of its numbers undefined
 *
 * mpexp.c is included, so its static functions are reachable.
 */
static long smallops;	/* numbers a product was given whose upper half is 0 */
#ifdef SMALLOPS
#define	MUL(a, b)	(smallops += ((limb)(a) >> Lbits/2 == 0) + ((limb)(b) >> Lbits/2 == 0), (dlimb)(a)*(b))
#endif
#include "../../../libmp/mpexp.c"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <time.h>
#ifdef CTGRIND
#include <valgrind/memcheck.h>
#else
#define VALGRIND_MAKE_MEM_UNDEFINED(p, n)	USED(p)
#define VALGRIND_MAKE_MEM_DEFINED(p, n)	USED(p)
#endif

void *mallocz(ulong n, int clr){ void *p = malloc(n); if(p != nil && clr) memset(p, 0, n); return p; }

void
sysfatal(char *fmt, ...)
{
	va_list ap;

	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fprintf(stderr, "\n");
	abort();
}

static int fails;

static mpint*
unhex(char *s)
{
	uchar buf[2048];
	mpint *b;
	int n, i, l;
	unsigned v;
	char tmp[3];

	l = strlen(s);
	n = (l+1)/2;
	if(n > sizeof buf)
		abort();
	i = 0;
	if(l & 1){
		tmp[0] = s[0];
		tmp[1] = 0;
		sscanf(tmp, "%x", &v);
		buf[i++] = v;
		s++;
	}
	for(; i < n; i++, s += 2){
		tmp[0] = s[0];
		tmp[1] = s[1];
		tmp[2] = 0;
		sscanf(tmp, "%x", &v);
		buf[i] = v;
	}
	b = betomp(buf, n, nil);
	mpnorm(b);	/* betomp leaves a zero one digit long */
	return b;
}

static int
same(mpint *a, mpint *b)
{
	return a->sign == b->sign && mpcmp(a, b) == 0 && a->top == b->top;
}

static double
now(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec + ts.tv_nsec/1e9;
}

static ulong rstate = 88172645;

static void
gen(uchar *p, int n)
{
	while(n-- > 0){
		rstate ^= rstate << 13;
		rstate ^= rstate >> 7;
		rstate ^= rstate << 17;
		*p++ = rstate;
	}
}

static void
fail(char *what, int line)
{
	fails++;
	if(fails < 20)
		fprintf(stderr, "FAIL: %s, line %d\n", what, line);
}

static int
vectors(char *file)
{
	FILE *f;
	static char lb[16384];
	char *fs[4], *p;
	mpint *b, *e, *m, *r, *got, *x, *y;
	int line, i, n;

	f = fopen(file, "r");
	if(f == nil){
		perror(file);
		return -1;
	}
	n = 0;
	for(line = 1; fgets(lb, sizeof lb, f) != nil; line++){
		p = lb;
		for(i = 0; i < 4; i++){
			fs[i] = strtok(p, " \n");
			p = nil;
		}
		if(fs[3] == nil)
			continue;
		b = unhex(fs[0]);
		e = unhex(fs[1]);
		m = unhex(fs[2]);
		r = unhex(fs[3]);
		got = mpnew(0);

		mpexp(b, e, m, got);
		if(!same(got, r))
			fail("mpexp", line);
		mpexpslow(b, e, m, got);
		if(!same(got, r))
			fail("mpexpslow", line);

		// the result in place of each operand
		x = mpcopy(b);
		mpexp(x, e, m, x);
		if(!same(x, r))
			fail("res == b", line);
		mpfree(x);
		x = mpcopy(e);
		mpexp(b, x, m, x);
		if(!same(x, r))
			fail("res == e", line);
		mpfree(x);
		x = mpcopy(m);
		mpexp(b, e, x, x);
		if(!same(x, r))
			fail("res == m", line);
		mpfree(x);

		// a negative base is reduced and takes the same path: against the general one
		if(b->top > 0){
			x = mpcopy(b);
			x->sign = -1;
			mpexp(x, e, m, got);
			y = mpnew(0);
			mpexpslow(x, e, m, y);
			if(!same(got, y))
				fail("negative base", line);
			mpfree(x);
			mpfree(y);
		}

		mpfree(b);
		mpfree(e);
		mpfree(m);
		mpfree(r);
		mpfree(got);
		n++;
	}
	fclose(f);
	return n;
}

static void
randoms(int count)
{
	mpint *b, *e, *m, *r1, *r2;
	int i, mb, eb, bb;
	uchar x[2];

	b = mpnew(0);
	e = mpnew(0);
	m = mpnew(0);
	r1 = mpnew(0);
	r2 = mpnew(0);
	for(i = 0; i < count; i++){
		gen(x, 2);
		mb = 1 + (x[0] | x[1]<<8) % 1100;
		gen(x, 2);
		eb = 1 + (x[0] | x[1]<<8) % 1200;
		gen(x, 1);
		bb = 1 + mb + x[0] % 80;
		mprand(mb, gen, m);
		if(m->top == 0)
			itomp(1, m);
		m->p[0] |= 1;
		mprand(eb, gen, e);
		mprand(bb, gen, b);
		if(e->top == 0)
			continue;
		mpexp(b, e, m, r1);
		mpexpslow(b, e, m, r2);
		if(!same(r1, r2))
			fail("random", i);
	}
	mpfree(b);
	mpfree(e);
	mpfree(m);
	mpfree(r1);
	mpfree(r2);
}

/* mpmuladdmod against the product, sum and division it stands for */
static void
muladd(int count)
{
	mpint *a, *b, *c, *m, *r1, *r2, *x;
	int i, mb;
	uchar v[2];

	a = mpnew(0);
	b = mpnew(0);
	c = mpnew(0);
	m = mpnew(0);
	r1 = mpnew(0);
	r2 = mpnew(0);
	for(i = 0; i < count; i++){
		gen(v, 2);
		mb = 2 + (v[0] | v[1]<<8) % 700;
		mprand(mb, gen, m);
		if(m->top == 0)
			itomp(3, m);
		if(i % 5 != 0)
			m->p[0] |= 1;	/* one in five even, or 1: the general way */
		gen(v, 2);
		mprand(i % 7 == 0? mb + v[0] % 90: 1 + v[0] % mb, gen, a);
		mprand(i % 11 == 0? mb + v[1] % 90: mb, gen, b);
		mprand(mb, gen, c);
		if(i % 13 == 0)
			a->sign = -1;
		if(m->top == 0)
			continue;
		mpmul(a, b, r2);
		mpadd(r2, c, r2);
		mpmod(r2, m, r2);
		mpmuladdmod(a, b, c, m, r1);
		if(!same(r1, r2))
			fail("mpmuladdmod", i);
		mpmul(a, b, r2);
		mpmod(r2, m, r2);
		mpmuladdmod(a, b, nil, m, r1);
		if(!same(r1, r2))
			fail("mpmuladdmod with no c", i);
		// the result in place of an operand
		x = mpcopy(a);
		mpmuladdmod(x, b, nil, m, x);
		if(!same(x, r2))
			fail("mpmuladdmod res == a", i);
		mpfree(x);
		x = mpcopy(b);
		mpmuladdmod(a, x, nil, m, x);
		if(!same(x, r2))
			fail("mpmuladdmod res == b", i);
		mpfree(x);
	}
	mpfree(a);
	mpfree(b);
	mpfree(c);
	mpfree(m);
	mpfree(r1);
	mpfree(r2);
}

static void
timing(int bits)
{
	mpint *b, *e, *m, *r;
	double t0, fast, slow;
	int i, nf, ns;

	b = mprand(bits, gen, nil);
	e = mprand(bits, gen, nil);
	m = mprand(bits, gen, nil);
	m->p[0] |= 1;
	m->p[m->top-1] |= mpdighi;
	r = mpnew(0);
	nf = bits > 3000? 20: 100;
	ns = bits > 3000? 2: 5;
	t0 = now();
	for(i = 0; i < nf; i++)
		mpexp(b, e, m, r);
	fast = (now() - t0)/nf;
	t0 = now();
	for(i = 0; i < ns; i++)
		mpexpslow(b, e, m, r);
	slow = (now() - t0)/ns;
	printf("%d-bit modulus, %d-bit exponent: %.2f ms (was %.1f ms, %.0fx)\n",
		bits, bits, fast*1e3, slow*1e3, slow/fast);
	mpfree(b);
	mpfree(e);
	mpfree(m);
	mpfree(r);
}

static int
ct(int bits, int slow)
{
	mpint *b, *e, *m, *r;

	b = mprand(bits, gen, nil);
	e = mprand(bits, gen, nil);
	m = mprand(bits, gen, nil);
	m->p[0] |= 1;
	m->p[m->top-1] |= mpdighi;
	e->p[e->top-1] |= mpdighi;	/* its length is public */
	r = mpnew(0);
	VALGRIND_MAKE_MEM_UNDEFINED(e->p, e->top*sizeof(mpdigit));
	if(slow)
		mpexpslow(b, e, m, r);
	else
		mpexp(b, e, m, r);
	VALGRIND_MAKE_MEM_DEFINED(r->p, r->size*sizeof(mpdigit));
	VALGRIND_MAKE_MEM_DEFINED(&r->top, sizeof r->top);
	VALGRIND_MAKE_MEM_DEFINED(&r->sign, sizeof r->sign);
	return r->top > 0? 0: 1;
}

/* a secret base (and nothing else): k^(q-2) mod q; and mpmuladdmod's numbers */
static int
ctbase(int bits)
{
	mpint *b, *e, *m, *r, *c;

	b = mprand(bits-1, gen, nil);
	e = mprand(bits, gen, nil);
	c = mprand(bits-1, gen, nil);
	m = mprand(bits, gen, nil);
	m->p[0] |= 1;
	m->p[m->top-1] |= mpdighi;
	r = mpnew(0);
	VALGRIND_MAKE_MEM_UNDEFINED(b->p, b->top*sizeof(mpdigit));
	VALGRIND_MAKE_MEM_UNDEFINED(c->p, c->top*sizeof(mpdigit));
	mpexp(b, e, m, r);
	mpmuladdmod(r, b, c, m, r);
	VALGRIND_MAKE_MEM_DEFINED(r->p, r->size*sizeof(mpdigit));
	VALGRIND_MAKE_MEM_DEFINED(&r->top, sizeof r->top);
	VALGRIND_MAKE_MEM_DEFINED(&r->sign, sizeof r->sign);
	return 0;
}

/* RFC 3526's 2048-bit prime: 64 ones, the bits of pi, 64 ones */
static char dhprime[] =
	"FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74"
	"020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437"
	"4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
	"EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05"
	"98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB"
	"9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B"
	"E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718"
	"3995497CEA956AE515D2261898FA051015728E5A8AACAA68FFFFFFFFFFFFFFFF";

/*
 * The multiplier is given as many small numbers whatever the exponent: a
 * Cortex-A53 multiplies by one faster.  The generator 2 and a random base.
 */
static int
operands(void)
{
	mpint *b, *e, *m, *r;
	uchar buf[256];
	long n0;
	int i, g, k;

	for(i = 0; i < 256; i++){
		sscanf(dhprime+2*i, "%2x", &k);
		buf[i] = k;
	}
	m = betomp(buf, 256, nil);
	r = mpnew(0);
	for(g = 0; g < 2; g++){
		b = g == 0 ? itomp(2, nil) : mprand(2047, gen, nil);
		n0 = 0;
		for(i = 0; i < 14; i++){
			e = mprand(2048, gen, nil);
			e->p[e->top-1] |= (mpdigit)1 << (Dbits-1);
			switch(i){
			case 0: break;	/* what the others are held to */
			case 1: for(k = 0; k < e->top; k++) e->p[k] = 0; e->p[0] = 1; break;
			case 2: for(k = 0; k < e->top-1; k++) e->p[k] = 0; break;
			case 3: for(k = 0; k < e->top; k++) e->p[k] = ~(mpdigit)0; break;
			case 4: for(k = 0; k < e->top/2; k++) e->p[k] = 0; break;
			case 5: for(k = e->top/2; k < e->top; k++) e->p[k] = 0; break;
			case 6: for(k = 0; k < e->top; k++) e->p[k] &= e->p[(k+1) % e->top]; break;
			default: for(k = 0; k < e->top; k++) if(k % 7 < i-6) e->p[k] = 0; break;
			}
			smallops = 0;
			mpexp(b, e, m, r);
			if(i == 0)
				n0 = smallops;
			/*
			 * a random limb's upper half is 0 once in 2^32 (2^16 with 32-bit
			 * limbs); and a result of 1 comes out of Montgomery form with one
			 * product by small numbers
			 */
			else if(labs(smallops - n0) > (Lbits == 64 ? 1200 : 6000)){
				printf("FAIL: base %s, exponent %d: %ld small numbers multiplied, %ld for a random one\n",
					g == 0 ? "2" : "random", i, smallops, n0);
				fails++;
			}
			mpfree(e);
		}
		printf("base %s: %ld small numbers multiplied\n", g == 0 ? "2" : "random", n0);
		mpfree(b);
	}
	return fails != 0;
}

int
main(int argc, char **argv)
{
	int n;

	if(argc == 3 && strcmp(argv[1], "ct") == 0)
		return ct(atoi(argv[2]), 0);
	if(argc == 3 && strcmp(argv[1], "ctbase") == 0)
		return ctbase(atoi(argv[2]));
	if(argc == 3 && strcmp(argv[1], "ctslow") == 0)
		return ct(atoi(argv[2]), 1);
	if(argc == 2 && strcmp(argv[1], "operands") == 0)
		return operands();
	if(argc != 2){
		fprintf(stderr, "usage: mptest vectors.txt | mptest operands (built -DSMALLOPS) | mptest ct|ctslow|ctbase bits\n");
		return 2;
	}
	n = vectors(argv[1]);
	if(n < 0)
		return 1;
	printf("%d known answers\n", n);
	fflush(stdout);
	randoms(2000);
	printf("2000 random operands against the general path\n");
	muladd(3000);
	printf("3000 mpmuladdmod against the product, sum and division\n");
	if(fails == 0){
		timing(1024);
		timing(2048);
		timing(3072);
		timing(4096);
	}
	if(fails){
		printf("%d failures\n", fails);
		return 1;
	}
	return 0;
}
