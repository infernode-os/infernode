/*
 * tests/host/cnvectors/pqdsa.c: libsec's ML-DSA against crypto-notes'
 * standards note: the cases its files keep (NIST's ACVP, Wycheproof)
 * and those its generator makes from the mathematics of FIPS 204
 * (tools/random/Fips204.py SEED COUNT), which has the inner functions
 * no library exposes: Decompose, MakeHint and UseHint near every
 * boundary, Power2Round, the hint's encoding with every kind of bad
 * one, the samplers, the NTT and the encodings of keys, with whole
 * keys and signatures against the package cryptography.
 * tests/host/cn_pq_test.sh runs it.
 *
 *	pqdsa file ...
 *
 * mldsa.c is included, for its static functions and constants.  A
 * polynomial of the note's is 256 coefficients of four bytes, low
 * first, signed; comparisons are mod q.  What libsec has not is passed
 * over and counted: ML-DSA-44, HashML-DSA, messages that end within a
 * byte, keys and signatures of other lengths (the functions take
 * arrays), and the steps of the signing loop by themselves.
 */
#include <stdio.h>
#include "../../../libsec/mldsa.c"
#include "vec.h"

extern void	mldsa_decompose(int32*, int32*, int32, int32);
extern int32	mldsa_usehint(int32, int32, int32);

void*	mallocz(ulong n, int clr) { USED(clr); return calloc(1, n); }
void	sysfatal(char *fmt, ...) { fprintf(stderr, "pqdsa: sysfatal: %s\n", fmt); exit(3); }
void	werrstr(char *fmt, ...) { USED(fmt); }
int	fprint(int fd, char *fmt, ...) { USED(fd); USED(fmt); return 0; }

static uchar rndq[64];
static int nrnd, rndoff;
int
genrandomtry(uchar *p, int n)
{
	if(rndoff + n > nrnd)
		return -1;
	memmove(p, rndq + rndoff, n);
	rndoff += n;
	return 0;
}
void	genrandom(uchar *p, int n) { if(genrandomtry(p, n) < 0){ fprintf(stderr, "pqdsa: genrandom with nothing queued\n"); exit(3); } }
void	prng(uchar *p, int n) { genrandom(p, n); }

typedef struct Set Set;
struct Set {
	char	*name;
	int	set, k, l, eta, tau, omega, clen;
	int	pk, sk, sig;
};
static Set sets[] = {
	{"ML-DSA-65.", 65, MLDSA65_K, MLDSA65_L, MLDSA65_ETA, MLDSA65_TAU, MLDSA65_OMEGA, MLDSA65_CTILDELEN, MLDSA65_PKLEN, MLDSA65_SKLEN, MLDSA65_SIGLEN},
	{"ML-DSA-87.", 87, MLDSA87_K, MLDSA87_L, MLDSA87_ETA, MLDSA87_TAU, MLDSA87_OMEGA, MLDSA87_CTILDELEN, MLDSA87_PKLEN, MLDSA87_SKLEN, MLDSA87_SIGLEN},
};
enum { G2 = (MLDSA_Q - 1) / 32 };

static int32
modq(vlong v)
{
	v %= MLDSA_Q;
	if(v < 0)
		v += MLDSA_Q;
	return v;
}

static int32
le32(const uchar *p)
{
	return (int32)((u32int)p[0] | (u32int)p[1]<<8 | (u32int)p[2]<<16 | (u32int)p[3]<<24);
}

static void
getpoly(int32 *f, const uchar *p)
{
	int i;

	for(i = 0; i < 256; i++)
		f[i] = le32(p + 4*i);
}

/* n polynomials of libsec's against the note's, mod q */
static void
samepolys(int32 (*f)[MLDSA_N], int n, Tok *want, char *what)
{
	int i, j;

	vchecks++;
	if(want->kind != Vbytes || want->n != n*1024){
		vfail(what);
		return;
	}
	for(i = 0; i < n; i++)
		for(j = 0; j < 256; j++)
			if(modq(f[i][j]) != modq(le32(want->p + 1024*i + 4*j))){
				vfail(what);
				return;
			}
}

static void
whole(Set *S, char *op, Line *l)
{
	static uchar pk[MLDSA87_PKLEN], sk[MLDSA87_SKLEN], sig[MLDSA87_SIGLEN];
	static uchar zero[32];
	uchar *mp, *key, *rnd;
	Tok *a, *r;
	int n, rv;

	a = l->a;
	r = l->r;
	if((strcmp(op, "KeyGen") == 0 || strcmp(op, "KeyGen_internal") == 0) && l->na == 1){
		if(!ISB(a[0], 32)){
			vskipped++;	/* a generator that fails */
			return;
		}
		vis(mldsa_keygen_internal(S->set, pk, sk, a[0].p) == 0, "key generation refused");
		vsame(pk, S->pk, &r[0], "public key");
		vsame(sk, S->sk, &r[1], "private key");
	}else if(strcmp(op, "publicKey") == 0 && l->na == 1 && ISB(a[0], 32)){
		vis(mldsa_keygen_internal(S->set, pk, sk, a[0].p) == 0, "key generation refused");
		vsame(pk, S->pk, &r[0], "public key");
	}else if((strcmp(op, "Sign") == 0 && l->na == 4) || (strcmp(op, "Sign_internal") == 0 && l->na == 3)
			|| (strcmp(op, "Sign_mu") == 0 && l->na == 3)){
		/* key (or its seed), message, [context,] the 32 random bytes or 0 for none */
		int ext = op[4] == 0, mu = op[4] == '_' && op[5] == 'm';
		Tok *rt = &a[l->na - 1];

		if(a[1].kind != Vbytes || (ext && (a[2].kind != Vbytes || a[2].n > 255)) || r[0].kind == Vfail
		|| !(ISB(*rt, 32) || (rt->kind == Vnum && rt->v == 0)) || (mu && a[1].n != 64)){
			vskipped++;
			return;
		}
		if(ISB(a[0], 32)){
			if(mldsa_keygen_internal(S->set, pk, sk, a[0].p) != 0){
				vfail("key generation refused");
				return;
			}
			key = sk;
		}else if(ISB(a[0], S->sk))
			key = a[0].p;
		else{
			vskipped++;
			return;
		}
		rnd = rt->kind == Vbytes ? rt->p : zero;
		if(mu)
			rv = mldsa_sign_internal(S->set, sig, nil, 0, a[1].p, rnd, key);
		else if(ext){
			n = 2 + a[2].n + a[1].n;
			mp = malloc(n + 1);
			mp[0] = 0;
			mp[1] = a[2].n;
			memmove(mp + 2, a[2].p, a[2].n);
			memmove(mp + 2 + a[2].n, a[1].p, a[1].n);
			rv = mldsa_sign_internal(S->set, sig, mp, n, nil, rnd, key);
			free(mp);
		}else
			rv = mldsa_sign_internal(S->set, sig, a[1].p, a[1].n, nil, rnd, key);
		vis(rv == 0, "signing refused");
		vsame(sig, S->sig, &r[0], "signature");
		if(ext && rt->kind == Vbytes){
			/* and through the interface programs call, the generator giving those bytes */
			memmove(rndq, rnd, 32);
			nrnd = 32;
			rndoff = 0;
			if(S->set == 65)
				rv = mldsa65_sign_ctx(sig, a[1].p, a[1].n, a[2].p, a[2].n, key);
			else
				rv = mldsa87_sign_ctx(sig, a[1].p, a[1].n, a[2].p, a[2].n, key);
			vis(rv == 0, "signing with a context refused");
			vsame(sig, S->sig, &r[0], "signature by the external interface");
		}
	}else if(strcmp(op, "Verify") == 0 && l->na == 4){
		/* pk M sig ctx => 0 or 1; a context past 255 bytes is no signature's */
		if(!ISB(a[0], S->pk) || a[1].kind != Vbytes || !ISB(a[2], S->sig) || a[3].kind != Vbytes || r[0].kind != Vnum){
			vskipped++;
			return;
		}
		if(S->set == 65)
			rv = mldsa65_verify_ctx(a[2].p, a[1].p, a[1].n, a[3].p, a[3].n, a[0].p);
		else
			rv = mldsa87_verify_ctx(a[2].p, a[1].p, a[1].n, a[3].p, a[3].n, a[0].p);
		vis((rv == 1) == (r[0].v == 1), r[0].v ? "a good signature refused" : "a bad signature taken");
	}else if((strcmp(op, "Verify_internal") == 0 || strcmp(op, "Verify_mu") == 0) && l->na == 3){
		if(!ISB(a[0], S->pk) || a[1].kind != Vbytes || !ISB(a[2], S->sig) || r[0].kind != Vnum){
			vskipped++;
			return;
		}
		if(op[7] == 'm'){
			if(a[1].n != 64){
				vskipped++;
				return;
			}
			rv = mldsa_verify_internal(S->set, a[2].p, nil, 0, a[1].p, a[0].p);
		}else
			rv = mldsa_verify_internal(S->set, a[2].p, a[1].p, a[1].n, nil, a[0].p);
		vis((rv == 1) == (r[0].v == 1), r[0].v ? "a good signature refused" : "a bad signature taken");
	}else
		vskipped++;
}

static void
inner(Set *S, char *op, Line *l)
{
	static int32 f[MLDSA_MAXK + MLDSA_MAXL][MLDSA_N], h[MLDSA_MAXK][MLDSA_N];
	static uchar buf[MLDSA87_SKLEN];
	Tok *a, *r;
	int32 a1, a0;
	int i, j, rv;

	a = l->a;
	r = l->r;
	if(strcmp(op, "Decompose") == 0 && l->na == 1){
		mldsa_decompose(&a1, &a0, a[0].v, G2);
		vis(a1 == r[0].v && a0 == r[1].v, "Decompose");
		vis(mldsa_highbits(a[0].v, G2) == r[0].v && mldsa_lowbits(a[0].v, G2) == r[1].v, "HighBits, LowBits");
	}else if(strcmp(op, "MakeHint") == 0 && l->na == 2){
		/* z as the signer has it, nearest zero, and as the note writes it, below q */
		vlong z = a[0].v;

		vis(mldsa_makehint(z > MLDSA_Q/2 ? z - MLDSA_Q : z, a[1].v, G2) == r[0].v, "MakeHint");
	}else if(strcmp(op, "UseHint") == 0 && l->na == 2){
		vis(mldsa_usehint(a[0].v, a[1].v, G2) == r[0].v, "UseHint");
	}else if(strcmp(op, "HintBitPack") == 0 && l->na == 1 && a[0].kind == Vbits && a[0].n == 256*S->k){
		for(i = 0; i < S->k; i++)
			for(j = 0; j < 256; j++)
				h[i][j] = a[0].p[256*i + j];
		rv = mldsa_pack_hint(buf, S->omega + S->k, h, S->k, S->omega);
		if(r[0].kind == Vfail)
			vis(rv < 0, "a hint with too many ones encoded");
		else{
			vis(rv >= 0, "HintBitPack refused");
			vsame(buf, S->omega + S->k, &r[0], "HintBitPack");
		}
	}else if(strcmp(op, "HintBitUnpack") == 0 && l->na == 1 && ISB(a[0], S->omega + S->k)){
		rv = mldsa_unpack_hint(h, S->k, a[0].p, S->omega);
		if(r[0].kind == Vfail)
			vis(rv < 0, "a hint that is no encoding taken");
		else{
			vis(rv == 0, "HintBitUnpack refused");
			vchecks++;
			for(i = 0; rv == 0 && i < S->k; i++)
				for(j = 0; j < 256; j++)
					if(h[i][j] != r[0].p[256*i + j]){
						vfail("HintBitUnpack");
						rv = 1;
						break;
					}
		}
	}else if(strcmp(op, "SampleInBall") == 0 && l->na == 1 && ISB(a[0], S->clen)){
		sample_challenge(f[0], a[0].p, a[0].n, S->tau);
		samepolys(f, 1, &r[0], "SampleInBall");
	}else if(strcmp(op, "RejBoundedPoly") == 0 && l->na == 1 && ISB(a[0], 66)){
		mldsa_poly_uniform_eta(f[0], a[0].p, a[0].p[64] | a[0].p[65]<<8, S->eta);
		samepolys(f, 1, &r[0], "RejBoundedPoly");
	}else if(strcmp(op, "ExpandS") == 0 && l->na == 1 && ISB(a[0], 64)){
		for(i = 0; i < S->l + S->k; i++)
			mldsa_poly_uniform_eta(f[i], a[0].p, i, S->eta);
		samepolys(f, S->l, &r[0], "ExpandS: s1");
		samepolys(f + S->l, S->k, &r[1], "ExpandS: s2");
	}else if(strcmp(op, "ExpandMask") == 0 && l->na == 2 && ISB(a[0], 64)){
		for(i = 0; i < S->l; i++)
			mldsa_poly_uniform_gamma1(f[i], a[0].p, (u16int)(a[1].v + i), 19);
		samepolys(f, S->l, &r[0], "ExpandMask");
	}else if(strcmp(op, "ExpandA") == 0 && l->na == 1 && ISB(a[0], 32) && r[0].kind == Vbytes && r[0].n == S->k*S->l*1024){
		Tok t;

		vchecks++;
		for(i = 0; i < S->k; i++)
			for(j = 0; j < S->l; j++){
				mldsa_poly_uniform(f[0], a[0].p, i, j);
				t = r[0];
				t.p += (i*S->l + j)*1024;
				t.n = 1024;
				vchecks--;
				samepolys(f, 1, &t, "ExpandA");
			}
	}else if(strcmp(op, "pkEncode") == 0 && l->na == 2 && ISB(a[0], 32) && ISB(a[1], S->k*1024) && r[0].kind == Vbytes){
		memmove(buf, a[0].p, 32);
		for(i = 0; i < S->k; i++){
			getpoly(f[0], a[1].p + 1024*i);
			mldsa_poly_pack_t1(buf + 32 + 320*i, f[0]);
		}
		vsame(buf, S->pk, &r[0], "pkEncode");
	}else if(strcmp(op, "pkDecode") == 0 && l->na == 1 && ISB(a[0], S->pk)){
		for(i = 0; i < S->k; i++)
			mldsa_poly_unpack_t1(f[i], a[0].p + 32 + 320*i);
		samepolys(f, S->k, &r[1], "pkDecode");
	}else if(strcmp(op, "skEncode") == 0 && l->na == 6 && r[0].kind == Vbytes
			&& ISB(a[3], S->l*1024) && ISB(a[4], S->k*1024) && ISB(a[5], S->k*1024)){
		int w = S->eta == 2 ? 96 : 128;
		uchar *p = buf;

		memmove(p, a[0].p, 32);
		memmove(p + 32, a[1].p, 32);
		memmove(p + 64, a[2].p, 64);
		p += 128;
		for(i = 0; i < S->l; i++, p += w){
			getpoly(f[0], a[3].p + 1024*i);
			mldsa_poly_pack_eta(p, f[0], S->eta);
		}
		for(i = 0; i < S->k; i++, p += w){
			getpoly(f[0], a[4].p + 1024*i);
			mldsa_poly_pack_eta(p, f[0], S->eta);
		}
		for(i = 0; i < S->k; i++, p += 416){
			getpoly(f[0], a[5].p + 1024*i);
			mldsa_poly_pack_t0(p, f[0]);
		}
		vsame(buf, S->sk, &r[0], "skEncode");
	}else if(strcmp(op, "skDecode") == 0 && l->na == 1 && ISB(a[0], S->sk)){
		int w = S->eta == 2 ? 96 : 128;
		uchar *p = a[0].p + 128;

		for(i = 0; i < S->l; i++, p += w)
			mldsa_poly_unpack_eta(f[i], p, S->eta);
		samepolys(f, S->l, &r[3], "skDecode: s1");
		for(i = 0; i < S->k; i++, p += w)
			mldsa_poly_unpack_eta(f[i], p, S->eta);
		samepolys(f, S->k, &r[4], "skDecode: s2");
		for(i = 0; i < S->k; i++, p += 416)
			mldsa_poly_unpack_t0(f[i], p);
		samepolys(f, S->k, &r[5], "skDecode: t0");
	}else
		whole(S, op, l);
}

static void
docase(Line *l)
{
	static int32 f[1][MLDSA_N], g[1][MLDSA_N], h[1][MLDSA_N];
	Tok *a, *r;
	char *op;
	int32 a1, a0, m64;
	int i;

	op = l->op;
	a = l->a;
	r = l->r;
	for(i = 0; i < nelem(sets); i++)
		if(strncmp(op, sets[i].name, strlen(sets[i].name)) == 0){
			inner(&sets[i], op + strlen(sets[i].name), l);
			return;
		}
	if(strcmp(op, "Power2Round") == 0 && l->na == 1){
		mldsa_power2round(&a1, &a0, a[0].v);
		vis(a1 == r[0].v && a0 == r[1].v, "Power2Round");
	}else if(strcmp(op, "RejNTTPoly") == 0 && l->na == 1 && ISB(a[0], 34)){
		mldsa_poly_uniform(f[0], a[0].p, a[0].p[33], a[0].p[32]);
		samepolys(f, 1, &r[0], "RejNTTPoly");
	}else if(strcmp(op, "NTT") == 0 && l->na == 1 && ISB(a[0], 1024)){
		getpoly(f[0], a[0].p);
		mldsa_ntt(f[0]);
		samepolys(f, 1, &r[0], "NTT");
		/* and of the representatives nearest zero */
		getpoly(f[0], a[0].p);
		for(i = 0; i < 256; i++)
			if(f[0][i] > MLDSA_Q/2)
				f[0][i] -= MLDSA_Q;
		mldsa_ntt(f[0]);
		samepolys(f, 1, &r[0], "NTT of negative representatives");
	}else if(strcmp(op, "NTTinv") == 0 && l->na == 1 && ISB(a[0], 1024)){
		/* mldsa_invntt takes what a product leaves: the transform over 2^32 */
		getpoly(f[0], a[0].p);
		for(i = 0; i < 256; i++)
			f[0][i] = mldsa_montgomery_reduce(f[0][i]);
		mldsa_invntt(f[0]);
		samepolys(f, 1, &r[0], "NTTinv");
	}else if(strcmp(op, "MultiplyNTT") == 0 && l->na == 2 && ISB(a[0], 1024) && ISB(a[1], 1024)){
		getpoly(f[0], a[0].p);
		getpoly(g[0], a[1].p);
		mldsa_poly_pointwise(h[0], f[0], g[0]);
		/* the product came out over 2^32 */
		m64 = modq((vlong)modq((vlong)1<<32) * modq((vlong)1<<32));
		for(i = 0; i < 256; i++)
			h[0][i] = mldsa_montgomery_reduce((vlong)h[0][i] * m64);
		samepolys(h, 1, &r[0], "MultiplyNTT");
	}else if(strcmp(op, "AddNTT") == 0 && l->na == 2 && ISB(a[0], 1024) && ISB(a[1], 1024)){
		getpoly(f[0], a[0].p);
		getpoly(g[0], a[1].p);
		mldsa_poly_add(h[0], f[0], g[0]);
		mldsa_poly_reduce(h[0]);
		samepolys(h, 1, &r[0], "AddNTT");
	}else if(strcmp(op, "MontgomeryReduce") == 0 && l->na == 1 && r[0].kind == Vnum){
		/* a 2^-32 mod q, for the a the code gives it */
		vlong y = a[0].v;
		vlong lim = ((vlong)1<<31) * MLDSA_Q;

		if(y <= -lim || y >= lim){
			vskipped++;
			return;
		}
		vis(modq(mldsa_montgomery_reduce(y)) == modq(r[0].v), "MontgomeryReduce");
	}else
		vskipped++;
}

int
main(int argc, char **argv)
{
	static char buf[1<<19];
	Line l;
	FILE *f;
	int i;

	if(argc < 2){
		fprintf(stderr, "usage: pqdsa file ...\n");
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
