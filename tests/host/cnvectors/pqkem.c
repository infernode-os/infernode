/*
 * tests/host/cnvectors/pqkem.c: libsec's ML-KEM against crypto-notes'
 * standards note: the cases its files keep (NIST's ACVP, known answers)
 * and those its generator makes from the mathematics of FIPS 203
 * (tools/random/Fips203.py SEED COUNT), which has the inner functions
 * that no library exposes: Compress and Decompress for every d,
 * ByteEncode and ByteDecode, SampleNTT, SamplePolyCBD, the NTT, its
 * inverse and the product, with the whole of ML-KEM-768 and -1024
 * against the package cryptography.  tests/host/cn_pq_test.sh runs it.
 *
 *	pqkem file ...
 *
 * mlkem_poly.c is included, for its static functions.  libsec keeps a
 * polynomial as int16s that are right mod q, and products in
 * Montgomery's form (mlkem_ntt.c): the comparisons are mod q, with the
 * factors of 2^16 put in or taken out as each function's comment says.
 * What libsec has not is passed over and counted: ML-KEM-512, the
 * K-PKE functions by themselves, strings of other lengths than a key
 * or ciphertext (the functions take arrays).
 */
#include <stdio.h>
#include "../../../libsec/mlkem_poly.c"
#include "vec.h"

void	mlkem_cbd2(int16*, const uchar*);
void	mlkem_cbd3(int16*, const uchar*);

void*	mallocz(ulong n, int clr) { USED(clr); return calloc(1, n); }
void	sysfatal(char *fmt, ...) { fprintf(stderr, "pqkem: sysfatal: %s\n", fmt); exit(3); }
void	werrstr(char *fmt, ...) { USED(fmt); }
int	fprint(int fd, char *fmt, ...) { USED(fd); USED(fmt); return 0; }

/* genrandom gives what a case queued: d and z, or m */
static uchar rndq[64];
static int nrnd, rndoff;
void
genrandom(uchar *p, int n)
{
	if(rndoff + n > nrnd){
		fprintf(stderr, "pqkem: genrandom asked for bytes no case gave\n");
		exit(3);
	}
	memmove(p, rndq + rndoff, n);
	rndoff += n;
}
int	genrandomtry(uchar *p, int n) { genrandom(p, n); return 0; }
void	prng(uchar *p, int n) { genrandom(p, n); }

static void
queue(const uchar *a, int na, const uchar *b, int nb)
{
	memmove(rndq, a, na);
	if(nb > 0)
		memmove(rndq + na, b, nb);
	nrnd = na + nb;
	rndoff = 0;
}

/* a polynomial of the note's: 256 coefficients, two bytes each, low first */
static void
getpoly(int16 *f, const uchar *p)
{
	int i;

	for(i = 0; i < 256; i++)
		f[i] = p[2*i] | p[2*i+1]<<8;
}

static void
samepoly(int16 *f, Tok *want, char *what)
{
	uchar b[512];
	int i;

	mlkem_poly_normalize(f);
	for(i = 0; i < 256; i++){
		b[2*i] = f[i];
		b[2*i+1] = f[i]>>8;
	}
	vsame(b, 512, want, what);
}

typedef struct Set Set;
struct Set {
	char	*name;
	int	pk, sk, ct;
	int	(*keygen)(uchar*, uchar*);
	int	(*encaps)(uchar*, uchar*, const uchar*);
	int	(*decaps)(uchar*, const uchar*, const uchar*);
	int	(*checkek)(const uchar*);
	int	(*checkdk)(const uchar*);
};
static Set sets[] = {
	{"ML-KEM-768.", MLKEM768_PKLEN, MLKEM768_SKLEN, MLKEM768_CTLEN, mlkem768_keygen, mlkem768_encaps, mlkem768_decaps, mlkem768_checkek, mlkem768_checkdk},
	{"ML-KEM-1024.", MLKEM1024_PKLEN, MLKEM1024_SKLEN, MLKEM1024_CTLEN, mlkem1024_keygen, mlkem1024_encaps, mlkem1024_decaps, mlkem1024_checkek, mlkem1024_checkdk},
};

static void
whole(Set *S, char *op, Line *l)
{
	static uchar pk[MLKEM1024_PKLEN], sk[MLKEM1024_SKLEN], ct[MLKEM1024_CTLEN];
	uchar ss[32];
	Tok *a, *r;
	int rv;

	a = l->a;
	r = l->r;
	if(strcmp(op, "KeyGen") == 0 && l->na == 2){
		/* d z => ek dk; a generator that fails is not libsec's to refuse here */
		if(!ISB(a[0], 32) || !ISB(a[1], 32)){
			vskipped++;
			return;
		}
		queue(a[0].p, 32, a[1].p, 32);
		vis(S->keygen(pk, sk) == 0, "key generation refused");
		vsame(pk, S->pk, &r[0], "encapsulation key");
		vsame(sk, S->sk, &r[1], "decapsulation key");
		vis(S->checkek(pk) == 0 && S->checkdk(sk) == 0, "a key just made does not pass its own checks");
	}else if(strcmp(op, "Encaps") == 0 && l->na == 2){
		/* ek m => K c, or fail for a key with a coefficient not below q */
		if(!ISB(a[0], S->pk) || !ISB(a[1], 32)){
			vskipped++;
			return;
		}
		queue(a[1].p, 32, nil, 0);
		rv = S->encaps(ct, ss, a[0].p);
		if(r[0].kind == Vfail){
			vis(rv != 0, "an encapsulation key that fails the modulus check was used");
			vis(S->checkek(a[0].p) != 0, "the key check takes a key that fails the modulus check");
		}else{
			vis(rv == 0, "encapsulation refused");
			vsame(ss, 32, &r[0], "shared secret");
			vsame(ct, S->ct, &r[1], "ciphertext");
		}
	}else if(strcmp(op, "Decaps") == 0 && l->na == 2){
		/* dk c => K, or fail for a key whose hash is not its key's */
		if(!ISB(a[0], S->sk) || !ISB(a[1], S->ct)){
			vskipped++;
			return;
		}
		if(r[0].kind == Vfail){
			vis(S->checkdk(a[0].p) != 0, "the key check takes a decapsulation key that fails the hash check");
			return;
		}
		vis(S->decaps(ss, a[1].p, a[0].p) == 0, "decapsulation refused");
		vsame(ss, 32, &r[0], "shared secret");
	}else if(strcmp(op, "Decaps-seed") == 0 && l->na == 2){
		/* d||z c => ek K, the ciphertext good or changed (then K is the rejection's) */
		if(!ISB(a[0], 64) || !ISB(a[1], S->ct) || r[0].kind == Vfail){
			vskipped++;
			return;
		}
		queue(a[0].p, 64, nil, 0);
		vis(S->keygen(pk, sk) == 0, "key generation refused");
		vsame(pk, S->pk, &r[0], "encapsulation key");
		vis(S->decaps(ss, a[1].p, sk) == 0, "decapsulation refused");
		vsame(ss, 32, &r[1], "shared secret");
	}else if(strcmp(op, "EncapsulationKeyCheck") == 0 && l->na == 1){
		if(!ISB(a[0], S->pk)){
			vskipped++;
			return;
		}
		vis((S->checkek(a[0].p) == 0) == (r[0].kind != Vfail), "encapsulation key check");
	}else if(strcmp(op, "DecapsulationKeyCheck") == 0 && l->na == 1){
		if(!ISB(a[0], S->sk)){
			vskipped++;
			return;
		}
		vis((S->checkdk(a[0].p) == 0) == (r[0].kind != Vfail), "decapsulation key check");
	}else
		vskipped++;
}

static void
docase(Line *l)
{
	int16 f[256], g[256], h[256];
	uchar buf[512];
	Tok *a, *r;
	char *op;
	int i, d;

	op = l->op;
	a = l->a;
	r = l->r;
	for(i = 0; i < nelem(sets); i++)
		if(strncmp(op, sets[i].name, strlen(sets[i].name)) == 0){
			whole(&sets[i], op + strlen(sets[i].name), l);
			return;
		}
	if(strcmp(op, "Compress") == 0 && l->na == 2){
		/* d x => the nearest integer to 2^d x / q, mod 2^d; libsec's is for d of 1 to 11 */
		d = a[0].v;
		if(d < 1 || d > 11){
			vskipped++;
			return;
		}
		vis(compress(a[1].v, d) == r[0].v, "Compress");
		/* and of the same number as mlkem_barrett_reduce leaves it, below zero */
		vis(compress(a[1].v > MLKEM_Q/2 ? a[1].v - MLKEM_Q : a[1].v, d) == r[0].v, "Compress of a negative representative");
	}else if(strcmp(op, "Decompress") == 0 && l->na == 2){
		d = a[0].v;
		if(d < 1 || d > 11){
			vskipped++;
			return;
		}
		vis(decompress(a[1].v, d) == r[0].v, "Decompress");
	}else if(strcmp(op, "ByteEncode") == 0 && l->na == 2 && ISB(a[1], 512)){
		d = a[0].v;
		if(d != 1 && d != 4 && d != 5 && d != 10 && d != 11 && d != 12){
			vskipped++;	/* the widths ML-KEM uses */
			return;
		}
		getpoly(f, a[1].p);
		mlkem_poly_encode(buf, f, d);
		vsame(buf, 32*d, &r[0], "ByteEncode");
	}else if(strcmp(op, "ByteDecode") == 0 && l->na == 2 && ISB(a[1], 32*a[0].v)){
		d = a[0].v;
		if(d != 1 && d != 4 && d != 5 && d != 10 && d != 11 && d != 12){
			vskipped++;
			return;
		}
		mlkem_poly_decode(f, a[1].p, d);
		samepoly(f, &r[0], "ByteDecode");
	}else if(strcmp(op, "SampleNTT") == 0 && l->na == 1 && ISB(a[0], 34)){
		mlkem_poly_sample_ntt(f, a[0].p, a[0].p[32], a[0].p[33]);
		samepoly(f, &r[0], "SampleNTT");
	}else if(strcmp(op, "SamplePolyCBD") == 0 && l->na == 2){
		if(a[0].v == 2 && ISB(a[1], 128))
			mlkem_cbd2(f, a[1].p);
		else if(a[0].v == 3 && ISB(a[1], 192))
			mlkem_cbd3(f, a[1].p);
		else{
			vskipped++;
			return;
		}
		samepoly(f, &r[0], "SamplePolyCBD");
	}else if(strcmp(op, "NTT") == 0 && l->na == 1 && ISB(a[0], 512)){
		getpoly(f, a[0].p);
		mlkem_ntt(f);
		mlkem_poly_reduce(f);
		samepoly(f, &r[0], "NTT");
		/* and of the representatives nearest zero, as the code has them */
		getpoly(f, a[0].p);
		for(i = 0; i < 256; i++)
			if(f[i] > MLKEM_Q/2)
				f[i] -= MLKEM_Q;
		mlkem_ntt(f);
		mlkem_poly_reduce(f);
		samepoly(f, &r[0], "NTT of negative representatives");
	}else if(strcmp(op, "NTTinv") == 0 && l->na == 1 && ISB(a[0], 512)){
		/* mlkem_invntt takes what a product leaves: the transform over 2^16 */
		getpoly(f, a[0].p);
		for(i = 0; i < 256; i++)
			f[i] = mlkem_montgomery_reduce(f[i]);
		mlkem_invntt(f);
		mlkem_poly_reduce(f);
		samepoly(f, &r[0], "NTTinv");
	}else if(strcmp(op, "MultiplyNTTs") == 0 && l->na == 2 && ISB(a[0], 512) && ISB(a[1], 512)){
		getpoly(f, a[0].p);
		getpoly(g, a[1].p);
		mlkem_poly_basemul(h, f, g);
		mlkem_poly_tomont(h);	/* the product came out over 2^16 */
		mlkem_poly_reduce(h);
		samepoly(h, &r[0], "MultiplyNTTs");
	}else
		vskipped++;
}

int
main(int argc, char **argv)
{
	static char buf[1<<17];
	Line l;
	FILE *f;
	int i;

	if(argc < 2){
		fprintf(stderr, "usage: pqkem file ...\n");
		return 2;
	}
	memset(&l, 0, sizeof l);
	for(i = 1; i < argc; i++){
		if((f = fopen(argv[i], "r")) == nil){
			perror(argv[i]);
			return 2;
		}
		vlineno = 0;
		while(vread(f, &l, buf, sizeof buf)){
			vcases++;
			docase(&l);
		}
		fclose(f);
	}
	printf("%d lines, %d not libsec's, %d checks, %d failed\n", vcases, vskipped, vchecks, vfails);
	return vfails != 0 || vchecks == 0;
}
