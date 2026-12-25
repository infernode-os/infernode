/*
 * tests/host/cnvectors/pqslh.c: libsec's SLH-DSA against crypto-notes'
 * standards note: the cases its files keep for SLH-DSA-SHAKE-192s and
 * -256s (NIST's ACVP, known answers), and those its generator makes
 * (tools/random/Fips205.py SEED COUNT) in another form, on parameter
 * sets small enough to sign in a moment: WOTS+ keys and signatures,
 * hypertree signatures good and changed, FORS, the hash functions, and
 * whole keys, signatures and verifications with contexts.  libsec's
 * pieces take n, h, d, a and k as arguments, so the generator's sets
 * run through the same code as the two the library offers.
 * tests/host/cn_pq_test.sh runs it.
 *
 *	pqslh [-s] file ...
 *
 * slhdsa.c is included, for its static functions.  What libsec has not
 * is passed over and counted: the SHA2 family, Winternitz digits other
 * than four bits, HashSLH-DSA, the f sets, tree numbers past 64 bits
 * (no set of the standard has them).  -s leaves out the two real sets'
 * signing, which is seconds each.
 */
#include <stdio.h>
#include "../../../libsec/slhdsa.c"
#include "vec.h"

extern int	slhdsa_wots_pkgen(uchar*, int, const uchar*, int, const uchar*, int, uchar*);
extern int	slhdsa_wots_sign(uchar*, int, const uchar*, const uchar*, int, const uchar*, int, uchar*);
extern int	slhdsa_wots_pk_from_sig(uchar*, int, const uchar*, const uchar*, const uchar*, int, uchar*);
extern void	slhdsa_F(uchar*, int, const uchar*, int, const uchar*, const uchar*, int);
extern void	slhdsa_H(uchar*, int, const uchar*, int, const uchar*, const uchar*, int, const uchar*, int);
extern void	slhdsa_Tl(uchar*, int, const uchar*, int, const uchar*, const uchar*, int);
extern void	slhdsa_PRF(uchar*, int, const uchar*, int, const uchar*, int, const uchar*);

void*	mallocz(ulong n, int clr) { USED(clr); return calloc(1, n); }
void	sysfatal(char *fmt, ...) { fprintf(stderr, "pqslh: sysfatal: %s\n", fmt); exit(3); }
void	werrstr(char *fmt, ...) { USED(fmt); }
int	fprint(int fd, char *fmt, ...) { USED(fd); USED(fmt); return 0; }
int	genrandomtry(uchar *p, int n) { USED(p); USED(n); return -1; }
void	genrandom(uchar *p, int n) { USED(p); USED(n); fprintf(stderr, "pqslh: genrandom called\n"); exit(3); }
void	prng(uchar *p, int n) { genrandom(p, n); }

static int slow = 1;
static int rootcases;

typedef struct P P;
struct P {
	int	n, h, d, hp, a, k;
	int	wlen, siglen, mdlen;
};

static void
derive(P *p)
{
	p->wlen = 2*p->n + 3;
	p->siglen = (1 + p->k*(p->a + 1) + p->h + p->d*p->wlen) * p->n;
	p->mdlen = (p->k*p->a + 7)/8 + (p->h - p->hp + 7)/8 + (p->hp + 7)/8;
}

/* a 0 or 1, or the word fail, as a truth */
static int
truth(Tok *t)
{
	return t->kind == Vnum && t->v == 1;
}

/* M' of the pure signature: 0, the context's length, the context */
static int
header(uchar *pre, Tok *ctx)
{
	pre[0] = 0;
	pre[1] = ctx->n;
	memmove(pre + 2, ctx->p, ctx->n);
	return 2 + ctx->n;
}

/* the cases every set has: a are the arguments after the set's own */
static void
scheme(P *p, char *op, Tok *a, int na, Tok *r, int hashed)
{
	uchar adrs[32], pre[2+255], dg[32], out[64];
	uchar *sig, *sk, *pk;
	int n, rv, prelen;

	n = p->n;
	sig = malloc(p->siglen + 1);
	sk = malloc(4*n);
	pk = malloc(2*n);
	if((strcmp(op, "slh_keygen_internal") == 0 || strcmp(op, "slh_keygen") == 0) && na == 3 && ISB(a[0], n) && ISB(a[1], n) && ISB(a[2], n)){
		vis(keygen_seeds(pk, sk, a[0].p, a[1].p, a[2].p, n, p->hp, p->d) == 0, "key generation refused");
		vsame(sk, 4*n, &r[0], "private key");
		vsame(pk, 2*n, &r[1], "public key");
	}else if(strcmp(op, "slh_sign_internal") == 0 && na == 3 && a[0].kind == Vbytes && ISB(a[1], 4*n)
			&& a[2].kind == Vbytes && (a[2].n == 0 || a[2].n == n)){
		rv = sign_core(sig, nil, 0, a[0].p, a[0].n, a[2].n ? a[2].p : nil, a[1].p, n, p->h, p->d, p->hp, p->a, p->k);
		vis(rv == 0, "signing refused");
		if(hashed){
			sha256(sig, p->siglen, dg, nil);
			vsame(dg, 32, &r[0], "signature's digest");
		}else
			vsame(sig, p->siglen, &r[0], "signature");
	}else if(strcmp(op, "slh_sign") == 0 && na == 4 && a[0].kind == Vbytes && a[1].kind == Vbytes
			&& ISB(a[2], 4*n) && a[3].kind == Vbytes && (a[3].n == 0 || a[3].n == n) && r[0].kind == Vbytes){
		if(a[1].n > 255){
			vskipped++;
			goto out;
		}
		prelen = header(pre, &a[1]);
		rv = sign_core(sig, pre, prelen, a[0].p, a[0].n, a[3].n ? a[3].p : nil, a[2].p, n, p->h, p->d, p->hp, p->a, p->k);
		vis(rv == 0, "signing refused");
		if(hashed){
			sha256(sig, p->siglen, dg, nil);
			vsame(dg, 32, &r[0], "signature's digest");
		}else
			vsame(sig, p->siglen, &r[0], "signature");
	}else if(strcmp(op, "slh_verify_internal") == 0 && na == 3 && a[0].kind == Vbytes && a[1].kind == Vbytes && ISB(a[2], 2*n)){
		rv = verify_core(a[1].p, a[1].n, nil, 0, a[0].p, a[0].n, a[2].p, n, p->h, p->d, p->hp, p->a, p->k);
		vis((rv == 1) == truth(&r[0]), truth(&r[0]) ? "a good signature refused" : "a bad signature taken");
	}else if(strcmp(op, "slh_verify") == 0 && na == 4 && a[0].kind == Vbytes && a[1].kind == Vbytes
			&& a[2].kind == Vbytes && ISB(a[3], 2*n)){
		if(a[2].n > 255){
			vskipped++;	/* the interface refuses it before this */
			goto out;
		}
		prelen = header(pre, &a[2]);
		rv = verify_core(a[1].p, a[1].n, pre, prelen, a[0].p, a[0].n, a[3].p, n, p->h, p->d, p->hp, p->a, p->k);
		vis((rv == 1) == truth(&r[0]), truth(&r[0]) ? "a good signature refused" : "a bad signature taken");
	}else if(strcmp(op, "wots_pkGen") == 0 && na == 3 && ISB(a[0], n) && ISB(a[1], n) && ISB(a[2], 32)){
		memmove(adrs, a[2].p, 32);
		vis(slhdsa_wots_pkgen(out, n, a[1].p, n, a[0].p, n, adrs) == 0, "wots_pkGen refused");
		vsame(out, n, &r[0], "wots_pkGen");
	}else if(strcmp(op, "wots_sign") == 0 && na == 4 && ISB(a[0], n) && ISB(a[1], n) && ISB(a[2], n) && ISB(a[3], 32)){
		memmove(adrs, a[3].p, 32);
		vis(slhdsa_wots_sign(sig, n, a[0].p, a[2].p, n, a[1].p, n, adrs) == 0, "wots_sign refused");
		vsame(sig, p->wlen*n, &r[0], "wots_sign");
	}else if(strcmp(op, "wots_pkFromSig") == 0 && na == 4 && ISB(a[0], p->wlen*n) && ISB(a[1], n) && ISB(a[2], n) && ISB(a[3], 32)){
		memmove(adrs, a[3].p, 32);
		vis(slhdsa_wots_pk_from_sig(out, n, a[0].p, a[1].p, a[2].p, n, adrs) == 0, "wots_pkFromSig refused");
		vsame(out, n, &r[0], "wots_pkFromSig");
	}else if(strcmp(op, "ht_sign") == 0 && na == 5 && ISB(a[0], n) && ISB(a[1], n) && ISB(a[2], n) && a[3].kind == Vnum && a[4].kind == Vnum){
		rv = slhdsa_ht_sign(sig, n, a[0].p, a[2].p, n, a[1].p, n, a[3].v, a[4].v, p->hp, p->d);
		vis(rv == 0, "ht_sign refused");
		vsame(sig, (p->h + p->d*p->wlen)*n, &r[0], "ht_sign");
	}else if(strcmp(op, "ht_verify") == 0 && na == 6 && ISB(a[0], n) && ISB(a[1], (p->h + p->d*p->wlen)*n) && ISB(a[2], n)
			&& a[3].kind == Vnum && a[4].kind == Vnum && ISB(a[5], n)){
		rv = slhdsa_ht_verify(a[1].p, n, a[0].p, a[2].p, n, a[5].p, a[3].v, a[4].v, p->hp, p->d);
		vis((rv == 1) == truth(&r[0]), truth(&r[0]) ? "a good hypertree signature refused" : "a changed hypertree signature taken");
		/* the root is compared whole: one that differs in any one byte is another */
		if(truth(&r[0]) && rootcases++ < 8){
			int j, bad;

			bad = 0;
			memmove(out, a[5].p, n);
			for(j = 0; j < n; j++){
				out[j] ^= 1 << (j & 7);
				if(slhdsa_ht_verify(a[1].p, n, a[0].p, a[2].p, n, out, a[3].v, a[4].v, p->hp, p->d) != 0)
					bad++;
				out[j] ^= 1 << (j & 7);
			}
			vis(bad == 0, "a hypertree signature taken under a root with one byte changed");
		}
	}else if(strcmp(op, "fors_sign") == 0 && na == 4 && a[0].kind == Vbytes && ISB(a[1], n) && ISB(a[2], n) && ISB(a[3], 32)){
		memmove(adrs, a[3].p, 32);
		/* in a buffer exactly its length, so that a tree too many is ASan's */
		uchar *fs = malloc(p->k*(p->a + 1)*n);
		vis(slhdsa_fors_sign(fs, n, a[0].p, a[2].p, n, a[1].p, n, adrs, p->k, p->a) == 0, "fors_sign refused");
		vsame(fs, p->k*(p->a + 1)*n, &r[0], "fors_sign");
		free(fs);
	}else if(strcmp(op, "fors_pkFromSig") == 0 && na == 4 && ISB(a[0], p->k*(p->a + 1)*n) && a[1].kind == Vbytes && ISB(a[2], n) && ISB(a[3], 32)){
		memmove(adrs, a[3].p, 32);
		vis(slhdsa_fors_pk_from_sig(out, n, a[0].p, a[1].p, a[2].p, n, adrs, p->k, p->a) == 0, "fors_pkFromSig refused");
		vsame(out, n, &r[0], "fors_pkFromSig");
	}else if(strcmp(op, "msg") == 0 && na == 4 && ISB(a[0], n) && ISB(a[1], n) && ISB(a[2], n) && a[3].kind == Vbytes && r[1].kind == Vbytes && r[1].n <= 64){
		slhdsa_PRF_msg(out, n, a[0].p, n, a[1].p, n, nil, 0, a[3].p, a[3].n);
		vsame(out, n, &r[0], "PRF_msg");
		slhdsa_H_msg(out, r[1].n, a[0].p, n, a[1].p, n, a[2].p, n, nil, 0, a[3].p, a[3].n);
		vsame(out, r[1].n, &r[1], "H_msg");
	}else if(strcmp(op, "PRF") == 0 && na == 4 && ISB(a[0], n) && ISB(a[1], 32) && ISB(a[2], n) && ISB(a[3], n)){
		slhdsa_PRF(out, n, a[0].p, n, a[2].p, n, a[1].p);
		vsame(out, n, &r[0], "PRF");
		slhdsa_F(out, n, a[0].p, n, a[1].p, a[2].p, n);
		vsame(out, n, &r[1], "F");
		slhdsa_H(out, n, a[0].p, n, a[1].p, a[2].p, n, a[3].p, n);
		vsame(out, n, &r[2], "H");
	}else if(strcmp(op, "T") == 0 && na == 4 && ISB(a[1], n) && ISB(a[2], 32) && a[3].kind == Vbytes){
		slhdsa_Tl(out, n, a[1].p, n, a[2].p, a[3].p, a[3].n);
		vsame(out, n, &r[0], "T");
	}else
		vskipped++;
out:
	free(sig);
	free(sk);
	free(pk);
}

static void
docase(Line *l)
{
	P p;
	Tok *a;
	char *op;
	int i, n, hashed;

	op = l->op;
	a = l->a;
	if(strncmp(op, "SHAKE.", 6) == 0 && l->na >= 6){
		/* the generator's sets: n h d a k lg */
		for(i = 0; i < 6; i++)
			if(a[i].kind != Vnum){
				vskipped++;
				return;
			}
		p.n = a[0].v;
		p.h = a[1].v;
		p.d = a[2].v;
		p.a = a[3].v;
		p.k = a[4].v;
		/* what the code is written for: four-bit digits, trees with leaves, its buffers */
		if(a[5].v != 4 || (p.n != 16 && p.n != 24 && p.n != 32) || p.d < 1 || p.h < 1 || p.h % p.d != 0
		|| p.h/p.d > 9 || p.h - p.h/p.d > 64 || p.a < 1 || p.a > 14 || p.k < 1 || p.k > 22){
			vskipped++;
			return;
		}
		p.hp = p.h / p.d;
		derive(&p);
		if(p.mdlen > MAX_MD_LEN){
			vskipped++;
			return;
		}
		scheme(&p, op + 6, a + 6, l->na - 6, l->r, 0);
		return;
	}
	if(strncmp(op, "SLH-DSA-SHAKE-192s.", 19) == 0){
		p = (P){S192_N, S192_H, S192_D, S192_HPRIME, S192_A, S192_K};
		op += 19;
	}else if(strncmp(op, "SLH-DSA-SHAKE-256s.", 19) == 0){
		p = (P){S256_N, S256_H, S256_D, S256_HPRIME, S256_A, S256_K};
		op += 19;
	}else{
		vskipped++;
		return;
	}
	derive(&p);
	/* a # after the name: the answer is the SHA-256 of the signature */
	n = strlen(op);
	hashed = n > 0 && op[n-1] == '#';
	if(hashed)
		op[n-1] = 0;
	if(!slow && strncmp(op, "slh_sign", 8) == 0){
		vskipped++;
		return;
	}
	scheme(&p, op, a, l->na, l->r, hashed);
}

/*
 * What the pieces refuse: a hash wider than their buffers (n is 32 at
 * most), a tree taller than the stack of nodes, more FORS roots than
 * the set of 256s has.  Each returns -1 and nothing else.
 */
static void
refusals(void)
{
	static uchar big[70*33], seed[33], out[64], adrs[32], md[64], fsig[23*15*32];
	uchar msg[33];

	memset(msg, 0, sizeof msg);
	vis(slhdsa_wots_pkgen(out, 33, seed, 33, seed, 33, adrs) == -1, "wots_pkGen takes n of 33");
	vis(slhdsa_wots_sign(big, 33, msg, seed, 33, seed, 33, adrs) == -1, "wots_sign takes n of 33");
	vis(slhdsa_wots_pk_from_sig(out, 33, big, msg, seed, 33, adrs) == -1, "wots_pkFromSig takes n of 33");
	vis(slhdsa_treehash(out, nil, 33, seed, 33, seed, 33, 0, 0, 2, -1) == -1, "treehash takes n of 33");
	vis(slhdsa_treehash(out, nil, 16, seed, 16, seed, 16, 0, 0, 10, -1) == -1, "treehash takes a tree of height 10");
	vis(slhdsa_fors_pk_from_sig(out, 32, fsig, md, seed, 32, adrs, 23, 1) == -1, "fors_pkFromSig takes 23 roots of 32 bytes");
	vis(slhdsa_fors_pk_from_sig(out, 32, fsig, md, seed, 32, adrs, 22, 1) == 0, "fors_pkFromSig refuses 22 roots of 32 bytes");
}

int
main(int argc, char **argv)
{
	static char buf[1<<18];
	Line l;
	FILE *f;
	int i;

	i = 1;
	if(argc > 1 && strcmp(argv[1], "-s") == 0){
		slow = 0;
		i++;
	}
	if(i >= argc){
		fprintf(stderr, "usage: pqslh [-s] file ...\n");
		return 2;
	}
	memset(&l, 0, sizeof l);
	for(; i < argc; i++){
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
	refusals();
	printf("%d lines, %d not libsec's, %d checks, %d failed\n", vcases, vskipped, vchecks, vfails);
	return vfails != 0 || vchecks == 0;
}
