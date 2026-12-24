/*
 * libsec/ecc.c (P-256, P-384) on the host, built by tests/host/ecc_test.sh.
 *
 *   ecctest vectors.txt	known answers from OpenSSL (d*G, ECDH, OpenSSL's
 *			ECDSA signatures verified, tampered ones refused);
 *			the complete formulas' edge cases (P+P, P+-P, the
 *			identity, a point with Z != 1, 0*G, n*G, (n+1)*G);
 *			keygen and ECDH round trips, sign then verify;
 *			invalid peer points refused; timing
 *   ecctest operands	(built -DSMALLOPS) recode's digits, and that the multiplier
 *			is given as many small numbers whatever the scalar
 *   ecctest ct WHAT	one operation with its secret marked undefined for
 *			valgrind's memcheck (ctgrind): a branch or an address
 *			that depends on it is reported
 *
 * ecc.c is included, so its static functions are reachable.
 */
#include "smallops.h"
#include "../../../libsec/ecc.c"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <fcntl.h>
#include <unistd.h>
#ifdef CTGRIND
#include <valgrind/memcheck.h>
#else
#define VALGRIND_MAKE_MEM_UNDEFINED(p, n)	USED(p)
#define VALGRIND_MAKE_MEM_DEFINED(p, n)	USED(p)
#endif

/* the base point, as ecc.c had it before its multiples were a table */
static void
ptbase(const Curve *C, Pt *r)
{
	mto(&C->p, r->x, C->gx);
	mto(&C->p, r->y, C->gy);
	mone(&C->p, r->z);
}

static void
ptidentity(const Curve *C, Pt *r)
{
	fzero(r->x, C->p.n);
	mone(&C->p, r->y);
	fzero(r->z, C->p.n);
}

void *mallocz(ulong n, int clr){ void *p = malloc(n); if(p != nil && clr) memset(p, 0, n); return p; }

static int stuckrng;	/* every byte the same (a generator that repeats) */
static uchar *script;	/* what the generator gives next, while there is some */
static int nscript;
static int secretrng;	/* mark what genrandom makes undefined (ct mode) */

void
genrandom(uchar *p, int n)
{
	static int fd = -1;

	if(fd < 0)
		fd = open("/dev/urandom", O_RDONLY);
	if(fd < 0 || read(fd, p, n) != n)
		abort();
	if(stuckrng)
		memset(p, 0x42, n);
	if(nscript >= n){
		memmove(p, script, n);
		script += n;
		nscript -= n;
	}
	if(secretrng)
		VALGRIND_MAKE_MEM_UNDEFINED(p, n);
}

static int fails;

static void
check(int ok, const char *what, const char *line)
{
	if(!ok){
		fails++;
		if(fails < 20)
			fprintf(stderr, "FAIL: %s %.70s\n", what, line);
	}
}

static void
unhex(const char *s, uchar *o, int n)
{
	unsigned v;
	int i;

	for(i = 0; i < n; i++){
		sscanf(s + 2*i, "%2x", &v);
		o[i] = v;
	}
}

static double
now(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec + ts.tv_nsec/1e9;
}

static int
pteq(const Curve *C, const Pt *a, const Pt *b)
{
	felem ax, ay, bx, by;
	int ia, ib;

	ia = ptaffine(C, ax, ay, a);
	ib = ptaffine(C, bx, by, b);
	if(ia < 0 || ib < 0)
		return ia == ib;
	return fequal(ax, bx, C->p.n) && fequal(ay, by, C->p.n);
}

static int
isidentity(const Curve *C, const Pt *a)
{
	felem x, y;

	return ptaffine(C, x, y, a) < 0;
}

/*
 * The base point's table (eccbase.h, made by mkeccbase.py in other
 * arithmetic): every entry is d * 16^(COMBD*t) * G as the general
 * multiplication makes it, d odd, and ptbasemul gives what ptmul gives for
 * the scalars at the edges (0, 1, n-1, n, n+1, all ones, one digit
 * alone in each place, all but one digit) and for random ones.
 */
static void
basetable(const Curve *C, const char *name)
{
	uchar k[48], nb[48];
	Pt G, a, b;
	felem one;
	char what[96];
	int n, nd, t, d, i, j, bad;

	n = C->p.n;
	nd = 2*C->nbytes;
	ptbase(C, &G);
	mone(&C->p, one);
	bad = 0;
	for(t = 0; t < nd/COMBD; t++)
		for(d = 1; d < 16; d += 2){
			memset(k, 0, sizeof k);
			i = COMBD*t;	/* the digit's place, from the least significant */
			k[C->nbytes-1 - i/2] = d << (i & 1 ? 4 : 0);
			ptmul(C, &a, k, &G);
			memmove(b.x, C->gtab + (t*NODD + d/2)*2*n, n*sizeof(limb));
			memmove(b.y, C->gtab + (t*NODD + d/2)*2*n + n, n*sizeof(limb));
			memmove(b.z, one, n*sizeof(limb));
			if(!pteq(C, &a, &b))
				bad++;
			gselect(C, &b, C->gtab + t*NODD*2*n, d/2, one);
			if(!pteq(C, &a, &b))
				bad++;
		}
	snprintf(what, sizeof what, "%s: the base point's table is its multiples, and gselect finds each", name);
	check(bad == 0, what, "");

	bad = 0;
	ftobytes(nb, C->q.m, C->q.n);
	for(i = 0; i < 400 + 4*nd; i++){
		genrandom(k, C->nbytes);
		switch(i){
		case 0: memset(k, 0, C->nbytes); break;
		case 1: memset(k, 0, C->nbytes); k[C->nbytes-1] = 1; break;
		case 2: memmove(k, nb, C->nbytes); k[C->nbytes-1]--; break;
		case 3: memmove(k, nb, C->nbytes); break;
		case 4: memmove(k, nb, C->nbytes); k[C->nbytes-1]++; break;
		case 5: memset(k, 0xFF, C->nbytes); break;
		default:
			if(i >= 400){
				/* one digit alone, 1 or 15; then every digit 15 but one, 0 or 1 */
				j = (i - 400) % nd;
				d = (i - 400) / nd;
				memset(k, d < 2 ? 0 : 0xFF, C->nbytes);
				k[C->nbytes-1 - j/2] &= ~(0xF << (j & 1 ? 4 : 0));
				k[C->nbytes-1 - j/2] |= (d == 0 ? 1 : d == 1 ? 15 : d == 2 ? 0 : 1) << (j & 1 ? 4 : 0);
			}
		}
		ptmul(C, &a, k, &G);
		ptbasemul(C, &b, k);
		if(!pteq(C, &a, &b))
			bad++;
	}
	snprintf(what, sizeof what, "%s: k*G by the table is k*G by the general multiplication, %d scalars", name, i);
	check(bad == 0, what, "");
}

/* recode's digits are odd and add up to k, or to the order less k; the multiplier is given the same whatever they are */
static void
operands(const Curve *C, const char *name)
{
	uchar k[48], u[48], nb[48], sig[96], h[48];
	Pt G, r;
	felem a, b, d, p16;
	limb even;
	char what[96];
	long n0, n1, m0 = 0, m1 = 0;
	int i, j, w, nd, v, bad, diff;

	nd = 2*C->nbytes;
	ptbase(C, &G);
	ftobytes(nb, C->q.m, C->q.n);
	bad = diff = 0;
	for(i = 0; i < 60; i++){
		genrandom(k, C->nbytes);
		switch(i){
		case 0: break;	/* what the others are held to */
		case 1: case 2: case 3: memset(k, 0, C->nbytes); k[C->nbytes-1] = i; break;
		case 4: case 5: memmove(k, nb, C->nbytes); k[C->nbytes-1] -= i-3; break;
		case 6: memset(k, 0, C->nbytes); k[0] = 0x40; break;
		case 7: memset(k, 0, C->nbytes/2); break;
		case 8: memset(k + C->nbytes/2, 0, C->nbytes/2); break;
		case 9: memset(k, 0x11, C->nbytes); break;
		case 10: memset(k, 0x10, C->nbytes); break;
		case 11: memset(k, 0, C->nbytes/2 + 7); break;
		default:
			if(i < 40)	/* so many digits 0 */
				for(j = 0; j < i; j++)
					k[j*7 % C->nbytes] &= j & 1 ? 0x0F : 0xF0;
		}
		k[0] &= 0x7F;	/* less than the order */
		even = recode(C, u, k);
		/* mod q, most significant first */
		fzero(a, C->q.n);
		fzero(p16, C->q.n);
		p16[0] = 16;
		mto(&C->q, p16, p16);
		for(j = 0; j < nd; j++){
			mmul(&C->q, a, a, p16);
			v = 2*((u[j/2] >> (j & 1 ? 0 : 4)) & 0xF) - 15;
			if((digit((v+15)/2, &w) != 0) != (v < 0) || 2*w+1 != abs(v))
				bad++;
			fzero(d, C->q.n);
			d[0] = abs(v);
			mto(&C->q, d, d);
			if(v < 0)
				msub(&C->q, a, a, d);
			else
				madd(&C->q, a, a, d);
		}
		mfrom(&C->q, a, a);
		bytestof(b, k, C->q.n);
		if(even)
			fsubb(b, C->q.m, b, C->q.n);
		if(!fequal(a, b, C->q.n) || (even != 0) != !(k[C->nbytes-1] & 1))
			bad++;

		smallops = 0;
		ptmul(C, &r, k, &G);
		n0 = smallops;
		smallops = 0;
		ptbasemul(C, &r, k);
		n1 = smallops;
		if(i == 0){
			m0 = n0;
			m1 = n1;
		}
		/* a random limb's upper half is 0 once in 2^32 */
		if(labs(n0 - m0) > 2 || labs(n1 - m1) > 2)
			diff++;
	}
	snprintf(what, sizeof what, "%s: a scalar's digits are odd and add up to it", name);
	check(bad == 0, what, "");
	printf("%s: %ld small numbers in a product, %ld in one of the base point\n", name, m0, m1);
	snprintf(what, sizeof what, "%s: as many small numbers multiplied (%ld, %ld) whatever the scalar", name, m0, m1);
	check(diff == 0, what, "");

	/*
	 * A signature by keys with limbs of 0: 1, 1/2 (one bit in the
	 * Montgomery domain), 2^k and the half of a key.  The key was
	 * multiplied as it is, and 1/2 took 73 cycles less.
	 */
	diff = 0;
	memset(h, 0x5A, sizeof h);
	for(i = 0; i < 12; i++){
		genrandom(k, C->nbytes);
		k[0] &= 0x7F;
		if(i == 1 || i == 3){
			memset(k, 0, C->nbytes);
			k[i == 1 ? C->nbytes-1 : 5] = 1;
		}
		if(i == 2){	/* (q+1)/2 */
			fcopy(a, C->q.m, C->q.n);
			a[0]++;
			for(j = 0; j < C->q.n; j++)
				a[j] = a[j]>>1 | (j+1 < C->q.n ? a[j+1]<<63 : 0);
			ftobytes(k, a, C->q.n);
		}
		if(i == 4)
			memset(k, 0, C->nbytes/2);
		if(i == 5)
			memset(k + C->nbytes/2, 0, C->nbytes/2);
		smallops = 0;
		if(ecdsasignrnd(C, sig, k, h, C->nbytes, h, 32) < 0)
			bad++;
		if(i == 0)
			m0 = smallops;
		if(labs(smallops - m0) > 2)
			diff++;
	}
	snprintf(what, sizeof what, "%s: as many small numbers multiplied (%ld) in a signature whatever the key", name, m0);
	check(bad == 0 && diff == 0, what, "");
}

static void
edgecases(const Curve *C, const char *name)
{
	Pt g, o, t, u, neg, a;
	felem bm;
	uchar k[48];
	int i;

	mto(&C->p, bm, C->b);
	ptbase(C, &g);
	ptidentity(C, &o);
	ptadd(C, &t, &g, &g, bm);
	ptdouble(C, &u, &g, bm);
	check(pteq(C, &t, &u), "P+P == 2P", name);
	neg = g;
	fzero(neg.y, C->p.n);
	msub(&C->p, neg.y, neg.y, g.y);
	ptadd(C, &t, &g, &neg, bm);
	check(isidentity(C, &t), "P + -P == O", name);
	ptadd(C, &t, &g, &o, bm);
	check(pteq(C, &t, &g), "P + O == P", name);
	ptadd(C, &t, &o, &g, bm);
	check(pteq(C, &t, &g), "O + P == P", name);
	ptadd(C, &t, &o, &o, bm);
	check(isidentity(C, &t), "O + O == O", name);
	ptdouble(C, &t, &o, bm);
	check(isidentity(C, &t), "2O == O", name);
	/* G with Z != 1 */
	a = g;
	for(i = 0; i < 3; i++){
		mmul(&C->p, a.x, a.x, bm);
		mmul(&C->p, a.y, a.y, bm);
		mmul(&C->p, a.z, a.z, bm);
	}
	check(pteq(C, &a, &g), "scaled G == G", name);
	ptadd(C, &t, &a, &g, bm);
	check(pteq(C, &t, &u), "scaled G + G == 2G", name);
	memset(k, 0, sizeof k);
	ptmul(C, &t, k, &g);
	check(isidentity(C, &t), "0G == O", name);
	ftobytes(k, C->q.m, C->q.n);
	ptmul(C, &t, k, &g);
	check(isidentity(C, &t), "nG == O", name);
	k[C->nbytes-1]++;
	ptmul(C, &t, k, &g);
	check(pteq(C, &t, &g), "(n+1)G == G", name);
}

static void
vectors(const char *file)
{
	FILE *f;
	char line[4096], kind[16], a[256], b[256], c[256], d[256], e[256];
	uchar priv[48], px[48], py[48], want[48], got[48], gx[48], gy[48], sig[96], hash[64];
	int bits, nb, hl, n;
	const Curve *C;
	ECpoint p2;
	ECpoint384 p3;
	Pt G, R;
	felem x, y;

	f = fopen(file, "r");
	if(f == NULL){
		perror(file);
		exit(2);
	}
	n = 0;
	while(fgets(line, sizeof line, f) != NULL){
		if(sscanf(line, "%15s %d", kind, &bits) != 2)
			continue;
		n++;
		nb = bits/8;
		C = bits == 256 ? &P256 : &P384;
		if(strcmp(kind, "pub") == 0){
			sscanf(line, "%*s %*d %255s %255s %255s", a, b, c);
			unhex(a, priv, nb);
			unhex(b, px, nb);
			unhex(c, py, nb);
			ptbase(C, &G);
			ptmul(C, &R, priv, &G);
			check(ptaffine(C, x, y, &R) == 0, "d*G is the identity", line);
			ftobytes(gx, x, C->p.n);
			ftobytes(gy, y, C->p.n);
			check(memcmp(gx, px, nb) == 0 && memcmp(gy, py, nb) == 0, "d*G", line);
		}else if(strcmp(kind, "ecdh") == 0){
			sscanf(line, "%*s %*d %255s %255s %255s %255s", a, b, c, d);
			unhex(a, priv, nb);
			unhex(b, px, nb);
			unhex(c, py, nb);
			unhex(d, want, nb);
			if(bits == 256){
				memmove(p2.x, px, 32);
				memmove(p2.y, py, 32);
				check(p256_ecdh(got, priv, &p2) == 0 && memcmp(got, want, 32) == 0, "p256_ecdh", line);
			}else{
				memmove(p3.x, px, 48);
				memmove(p3.y, py, 48);
				check(p384_ecdh(got, priv, &p3) == 0 && memcmp(got, want, 48) == 0, "p384_ecdh", line);
			}
		}else if(strcmp(kind, "badecdh") == 0){
			/* tests/host/ecc/edges.py: a coordinate with p added to it */
			sscanf(line, "%*s %*d %255s %255s %255s", a, b, c);
			unhex(a, priv, nb);
			unhex(b, px, nb);
			unhex(c, py, nb);
			if(bits == 256){
				memmove(p2.x, px, 32);
				memmove(p2.y, py, 32);
				check(p256_ecdh(got, priv, &p2) != 0, "p256_ecdh refuses a coordinate not below p", line);
			}else{
				memmove(p3.x, px, 48);
				memmove(p3.y, py, 48);
				check(p384_ecdh(got, priv, &p3) != 0, "p384_ecdh refuses a coordinate not below p", line);
			}
		}else if(strcmp(kind, "ver") == 0){
			/* edges.py: signatures no library makes, and whether each verifies */
			int want, rv;

			want = -1;
			sscanf(line, "%*s %*d %255s %255s %255s %255s %255s %d", a, b, c, d, e, &want);
			unhex(a, px, nb);
			unhex(b, py, nb);
			hl = strlen(c)/2;
			unhex(c, hash, hl);
			unhex(d, sig, nb);
			unhex(e, sig+nb, nb);
			if(bits == 256){
				memmove(p2.x, px, 32);
				memmove(p2.y, py, 32);
				rv = p256_ecdsa_verify(sig, &p2, hash, hl);
			}else{
				memmove(p3.x, px, 48);
				memmove(p3.y, py, 48);
				rv = p384_ecdsa_verify(sig, &p3, hash, hl);
			}
			check(rv == want, want ? "an edge signature that is one refused" : "an edge signature that is none taken", line);
		}else if(strcmp(kind, "sig") == 0){
			sscanf(line, "%*s %*d %255s %255s %255s %255s %255s", a, b, c, d, e);
			unhex(a, px, nb);
			unhex(b, py, nb);
			hl = strlen(c)/2;
			unhex(c, hash, hl);
			unhex(d, sig, nb);
			unhex(e, sig+nb, nb);
			if(bits == 256){
				memmove(p2.x, px, 32);
				memmove(p2.y, py, 32);
				check(p256_ecdsa_verify(sig, &p2, hash, hl) == 1, "p256 verifies OpenSSL's signature", line);
				sig[5] ^= 1;
				check(p256_ecdsa_verify(sig, &p2, hash, hl) == 0, "p256 refuses a changed r", line);
				sig[5] ^= 1;
				hash[0] ^= 0x80;
				check(p256_ecdsa_verify(sig, &p2, hash, hl) == 0, "p256 refuses a changed hash", line);
			}else{
				memmove(p3.x, px, 48);
				memmove(p3.y, py, 48);
				check(p384_ecdsa_verify(sig, &p3, hash, hl) == 1, "p384 verifies OpenSSL's signature", line);
				sig[nb+5] ^= 1;
				check(p384_ecdsa_verify(sig, &p3, hash, hl) == 0, "p384 refuses a changed s", line);
				sig[nb+5] ^= 1;
				hash[0] ^= 0x80;
				check(p384_ecdsa_verify(sig, &p3, hash, hl) == 0, "p384 refuses a changed hash", line);
			}
		}
	}
	fclose(f);
	check(n >= 150, "vectors read", file);
	printf("%d known answers\n", n);
}

static void
roundtrips(void)
{
	uchar da[48], db[48], s1[48], s2[48], sig[64], sig3[96], hash[32], h384[48];
	ECpoint A, B;
	ECpoint384 A3, B3;
	int i;

	for(i = 0; i < 50; i++){
		check(p256_keygen(da, &A) == 0 && p256_keygen(db, &B) == 0, "p256_keygen", "");
		check(p256_ecdh(s1, da, &B) == 0 && p256_ecdh(s2, db, &A) == 0 && memcmp(s1, s2, 32) == 0, "p256 ECDH round trip", "");
		check(p384_keygen(da, &A3) == 0 && p384_keygen(db, &B3) == 0, "p384_keygen", "");
		check(p384_ecdh(s1, da, &B3) == 0 && p384_ecdh(s2, db, &A3) == 0 && memcmp(s1, s2, 48) == 0, "p384 ECDH round trip", "");
		genrandom(hash, sizeof hash);
		check(p256_ecdsa_sign(sig, da, hash, 32) == 0, "p256 sign", "");
		check(p256_keygen(da, &A) == 0 && p256_ecdsa_sign(sig, da, hash, 32) == 0, "p256 sign", "");
		check(p256_ecdsa_verify(sig, &A, hash, 32) == 1, "p256 sign, then verify", "");
		hash[31] ^= 1;
		check(p256_ecdsa_verify(sig, &A, hash, 32) == 0, "p256 verify refuses another hash", "");
		/* P-384 signing (TLS's CNSA mode): over SHA-384's 48 bytes */
		genrandom(h384, sizeof h384);
		check(p384_keygen(da, &A3) == 0 && p384_ecdsa_sign(sig3, da, h384, 48) == 0, "p384 sign", "");
		check(p384_ecdsa_verify(sig3, &A3, h384, 48) == 1, "p384 sign, then verify", "");
		h384[47] ^= 1;
		check(p384_ecdsa_verify(sig3, &A3, h384, 48) == 0, "p384 verify refuses another hash", "");
		h384[47] ^= 1;
		check(p384_ecdsa_verify(sig3, &B3, h384, 48) == 0, "p384 verify refuses another key", "");
	}
}

static void
badpoints(void)
{
	uchar d[48], s[48];
	ECpoint A, bad;
	ECpoint384 A3, bad3;

	p256_keygen(d, &A);
	bad = A;
	bad.x[31] ^= 1;
	check(p256_ecdh(s, d, &bad) != 0, "P-256 off-curve point refused", "");
	memset(&bad, 0, sizeof bad);
	check(p256_ecdh(s, d, &bad) != 0, "P-256 (0,0) refused", "");
	bad = A;
	ftobytes(bad.x, P256.p.m, 4);
	check(p256_ecdh(s, d, &bad) != 0, "P-256 x = p refused", "");
	p384_keygen(d, &A3);
	bad3 = A3;
	bad3.y[0] ^= 0x10;
	check(p384_ecdh(s, d, &bad3) != 0, "P-384 off-curve point refused", "");
	memset(&bad3, 0, sizeof bad3);
	check(p384_ecdh(s, d, &bad3) != 0, "P-384 (0,0) refused", "");
	bad3 = A3;
	ftobytes(bad3.y, P384.p.m, 6);
	check(p384_ecdh(s, d, &bad3) != 0, "P-384 y = p refused", "");
}

/*
 * FIPS 186-5 6.3.1: a private key is from 1 to n-1.  With 0 or n (which
 * is 0 once reduced) a signature was made, which no key verifies.
 */
static void
badkeys(void)
{
	uchar d[48], sig[96], hash[32];

	/* ECDH with a key of 0 or n: the result is the point at infinity, which has no x */
	{
		uchar k[48], ss[48];
		ECpoint A;
		ECpoint384 A3;

		p256_keygen(k, &A);
		p384_keygen(k, &A3);
		memset(k, 0, sizeof k);
		check(p256_ecdh(ss, k, &A) != 0, "P-256 ECDH with a key of 0 refused", "");
		check(p384_ecdh(ss, k, &A3) != 0, "P-384 ECDH with a key of 0 refused", "");
		ftobytes(k, P256.q.m, 4);
		check(p256_ecdh(ss, k, &A) != 0, "P-256 ECDH with a key of n refused", "");
		ftobytes(k, P384.q.m, 6);
		check(p384_ecdh(ss, k, &A3) != 0, "P-384 ECDH with a key of n refused", "");
	}

	memset(hash, 0x5a, sizeof hash);
	memset(d, 0, sizeof d);
	check(p256_ecdsa_sign(sig, d, hash, 32) != 0, "P-256 signing with a key of 0 refused", "");
	ftobytes(d, P256.q.m, 4);
	check(p256_ecdsa_sign(sig, d, hash, 32) != 0, "P-256 signing with a key of n refused", "");
	d[31] ^= 1;	/* n is odd: n-1 */
	check(p256_ecdsa_sign(sig, d, hash, 32) == 0, "P-256 signing with a key of n-1", "");
	memset(d, 0, sizeof d);
	d[31] = 1;
	check(p256_ecdsa_sign(sig, d, hash, 32) == 0, "P-256 signing with a key of 1", "");

	memset(d, 0, sizeof d);
	check(p384_ecdsa_sign(sig, d, hash, 32) != 0, "P-384 signing with a key of 0 refused", "");
	ftobytes(d, P384.q.m, 6);
	check(p384_ecdsa_sign(sig, d, hash, 32) != 0, "P-384 signing with a key of n refused", "");
	d[47] ^= 1;	/* n is odd: n-1 */
	check(p384_ecdsa_sign(sig, d, hash, 32) == 0, "P-384 signing with a key of n-1", "");
}

/*
 * RFC 6979 A.2.5 and A.2.6: the deterministic signatures of "sample"
 * and "test" with P-256 and SHA-256, and of "sample" with P-384 and
 * SHA-384 (the digests are the messages': hashlib's).  With random
 * bytes beside the key and the digest, another signature each time,
 * which verifies.
 */
static void
rfc6979(void)
{
	static struct { int c; const char *x, *h, *r, *s; } v[] = {
	{ 256, "C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721",
		"AF2BDBE1AA9B6EC1E2ADE1D694F41FC71A831D0268E9891562113D8A62ADD1BF",
		"EFD48B2AACB6A8FD1140DD9CD45E81D69D2C877B56AAF991C34D0EA84EAF3716",
		"F7CB1C942D657C41D436C7A1B6E29F65F3E900DBB9AFF4064DC4AB2F843ACDA8" },
	{ 256, "C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721",
		"9F86D081884C7D659A2FEAA0C55AD015A3BF4F1B2B0B822CD15D6C15B0F00A08",
		"F1ABB023518351CD71D881567B1EA663ED3EFCF6C5132B354F28D3B0B7D38367",
		"019F4113742A2B14BD25926B49C649155F267E60D3814B4C0CC84250E46F0083" },
	{ 384, "6B9D3DAD2E1B8C1C05B19875B6659F4DE23C3B667BF297BA9AA47740787137D896D5724E4C70A825F872C9EA60D2EDF5",
		"9A9083505BC92276AEC4BE312696EF7BF3BF603F4BBD381196A029F340585312313BCA4A9B5B890EFEE42C77B1EE25FE",
		"94EDBB92A5ECB8AAD4736E56C691916B3F88140666CE9FA73D64C4EA95AD133C81A648152E44ACF96E36DD1E80FABE46",
		"99EF4AEB15F178CEA1FE40DB2603138F130E740A19624526203B6351D0A3A94FA329C145786E679E7B82C71A38628AC8" },
	};
	uchar x[48], h[48], want[96], sig[96], sig2[96], rnd[32];
	const Curve *C;
	ECpoint A;
	Pt g, r;
	felem ax, ay;
	int i, nb;

	for(i = 0; i < nelem(v); i++){
		C = v[i].c == 256? &P256: &P384;
		nb = C->nbytes;
		unhex(v[i].x, x, nb);
		unhex(v[i].h, h, nb);
		unhex(v[i].r, want, nb);
		unhex(v[i].s, want+nb, nb);
		memset(sig, 0, sizeof sig);
		check(ecdsasignrnd(C, sig, x, h, nb, nil, 0) == 0 && memcmp(sig, want, 2*nb) == 0,
			"RFC 6979's signature", v[i].r);
		/* hedged: another, and good */
		genrandom(rnd, sizeof rnd);
		check(ecdsasignrnd(C, sig2, x, h, nb, rnd, sizeof rnd) == 0 && memcmp(sig2, sig, 2*nb) != 0,
			"a hedged signature is another", v[i].r);
		if(v[i].c == 256){
			ptbase(C, &g);
			ptmul(C, &r, x, &g);
			ptaffine(C, ax, ay, &r);
			ftobytes(A.x, ax, C->p.n);
			ftobytes(A.y, ay, C->p.n);
			check(p256_ecdsa_verify(sig, &A, h, nb) == 1, "RFC 6979's signature verifies", v[i].r);
			check(p256_ecdsa_verify(sig2, &A, h, nb) == 1, "a hedged signature verifies", v[i].r);
			check(p256_ecdsa_sign(sig2, x, h, nb) == 0 && memcmp(sig2, sig, 2*nb) != 0
				&& p256_ecdsa_verify(sig2, &A, h, nb) == 1, "p256_ecdsa_sign is hedged", v[i].r);
		}
	}
}

/*
 * A generator that repeats (a machine's image started twice): two
 * messages signed with it must not have one nonce, which is one r.
 */
/*
 * Key generation with the generator scripted: a candidate of zeros, of
 * ones (not below n) and of n itself are passed over and the next one
 * taken as it is, with the public key that is its multiple of G; a
 * generator that never gives a number in 1..n-1 is a failure, and the
 * arrays are not left with the last candidate.
 */
static void
scripted(void)
{
	uchar buf[4*48], d[48], want[48], gx[48], gy[48];
	ECpoint A;
	ECpoint384 A3;
	Pt G, R;
	felem x, y;
	int i;

	memset(buf, 0, 32);
	memset(buf+32, 0xff, 32);
	ftobytes(buf+64, P256.q.m, 4);
	for(i = 0; i < 32; i++)
		buf[96+i] = want[i] = 0x11 + i;
	script = buf;
	nscript = 4*32;
	check(p256_keygen(d, &A) == 0, "P-256 keygen with three bad candidates first", "");
	check(nscript == 0 && memcmp(d, want, 32) == 0, "P-256 keygen takes the first candidate in 1..n-1", "");
	ptbase(&P256, &G);
	ptmul(&P256, &R, want, &G);
	ptaffine(&P256, x, y, &R);
	ftobytes(gx, x, 4);
	ftobytes(gy, y, 4);
	check(memcmp(A.x, gx, 32) == 0 && memcmp(A.y, gy, 32) == 0, "P-256 keygen's public key is the private key's", "");

	memset(buf, 0, 48);
	memset(buf+48, 0xff, 48);
	ftobytes(buf+96, P384.q.m, 6);
	for(i = 0; i < 48; i++)
		buf[144+i] = want[i] = 0x21 + i;
	script = buf;
	nscript = 4*48;
	check(p384_keygen(d, &A3) == 0, "P-384 keygen with three bad candidates first", "");
	check(nscript == 0 && memcmp(d, want, 48) == 0, "P-384 keygen takes the first candidate in 1..n-1", "");
	ptbase(&P384, &G);
	ptmul(&P384, &R, want, &G);
	ptaffine(&P384, x, y, &R);
	ftobytes(gx, x, 6);
	ftobytes(gy, y, 6);
	check(memcmp(A3.x, gx, 48) == 0 && memcmp(A3.y, gy, 48) == 0, "P-384 keygen's public key is the private key's", "");

	/*
	 * Signing takes 32 bytes of the generator into the nonce
	 * (hedged): the same bytes, key and hash give the same
	 * signature, and other bytes another r
	 */
	{
		uchar r1[32], r2[32], hash[32], s1[96], s2[96], s3[96];

		memset(r1, 0x33, sizeof r1);
		memset(r2, 0x44, sizeof r2);
		memset(hash, 0x5a, sizeof hash);
		for(i = 0; i < 32; i++)
			d[i] = 0x11 + i;
		script = r1; nscript = 32;
		check(p256_ecdsa_sign(s1, d, hash, 32) == 0 && nscript == 0, "P-256 signing takes 32 bytes of the generator", "");
		script = r1; nscript = 32;
		check(p256_ecdsa_sign(s2, d, hash, 32) == 0, "P-256 signing again", "");
		script = r2; nscript = 32;
		check(p256_ecdsa_sign(s3, d, hash, 32) == 0, "P-256 signing with other bytes", "");
		check(memcmp(s1, s2, 64) == 0, "P-256: the same random bytes, key and hash give the same signature", "");
		check(memcmp(s1, s3, 32) != 0, "P-256: other random bytes give another nonce", "");
		for(i = 0; i < 48; i++)
			d[i] = 0x21 + i;
		script = r1; nscript = 32;
		check(p384_ecdsa_sign(s1, d, hash, 32) == 0 && nscript == 0, "P-384 signing takes 32 bytes of the generator", "");
		script = r1; nscript = 32;
		check(p384_ecdsa_sign(s2, d, hash, 32) == 0, "P-384 signing again", "");
		script = r2; nscript = 32;
		check(p384_ecdsa_sign(s3, d, hash, 32) == 0, "P-384 signing with other bytes", "");
		check(memcmp(s1, s2, 96) == 0, "P-384: the same random bytes, key and hash give the same signature", "");
		check(memcmp(s1, s3, 48) != 0, "P-384: other random bytes give another nonce", "");
		nscript = 0;
	}

	/* nothing but ones, for longer than keygen tries */
	{
		static uchar ones[100*48];

		memset(ones, 0xff, sizeof ones);
		script = ones;
		nscript = sizeof ones;
		check(p256_keygen(d, &A) != 0, "P-256 keygen with no candidate in range is refused", "");
		script = ones;
		nscript = sizeof ones;
		check(p384_keygen(d, &A3) != 0, "P-384 keygen with no candidate in range is refused", "");
		nscript = 0;
	}
}

static void
stuck(void)
{
	uchar d[32], h1[32], h2[32], s1[64], s2[64];
	ECpoint A;

	p256_keygen(d, &A);
	genrandom(h1, sizeof h1);
	genrandom(h2, sizeof h2);
	stuckrng = 1;
	check(p256_ecdsa_sign(s1, d, h1, 32) == 0 && p256_ecdsa_sign(s2, d, h2, 32) == 0, "signing with a stuck generator", "");
	stuckrng = 0;
	check(memcmp(s1, s2, 32) != 0, "two messages signed with a generator that repeats have one nonce (r)", "");
	check(p256_ecdsa_verify(s1, &A, h1, 32) == 1 && p256_ecdsa_verify(s2, &A, h2, 32) == 1, "and verify", "");
}

static void
timing(void)
{
	uchar d[48], s[48];
	ECpoint A;
	ECpoint384 A3;
	double t0;
	int i, n;

	n = 50;
	t0 = now();
	for(i = 0; i < n; i++)
		p256_keygen(d, &A);
	printf("p256_keygen %.3f ms\n", (now()-t0)*1000/n);
	t0 = now();
	for(i = 0; i < n; i++)
		p256_ecdh(s, d, &A);
	printf("p256_ecdh   %.3f ms\n", (now()-t0)*1000/n);
	t0 = now();
	for(i = 0; i < n; i++)
		p384_keygen(d, &A3);
	printf("p384_keygen %.3f ms\n", (now()-t0)*1000/n);
	t0 = now();
	for(i = 0; i < n; i++)
		p384_ecdh(s, d, &A3);
	printf("p384_ecdh   %.3f ms\n", (now()-t0)*1000/n);
}

/* keep a result live: unused, the compiler deletes the work that made it */
static volatile uchar sinkv;

static void
sink(const void *p, int n)
{
	const uchar *b = p;
	uchar x;
	int i;

	x = 0;
	for(i = 0; i < n; i++)
		x ^= b[i];
	VALGRIND_MAKE_MEM_DEFINED(&x, 1);
	sinkv = x;
}

/* one operation, its secret undefined to memcheck */
static int
ct(const char *what)
{
	uchar d[48], s[48], sig[96], h[48];
	ECpoint A;
	ECpoint384 A3;
	Pt g, r;

	memset(&r, 0, sizeof r);
	memset(s, 0, sizeof s);
	memset(sig, 0, sizeof sig);
	p256_keygen(d, &A);
	p384_keygen(d, &A3);
	genrandom(d, sizeof d);
	d[0] &= 0x7F;	/* < n for both curves */
	genrandom(h, sizeof h);
	VALGRIND_MAKE_MEM_UNDEFINED(d, sizeof d);
	if(strcmp(what, "basemul256") == 0)
		ptbasemul(&P256, &r, d);
	else if(strcmp(what, "basemul384") == 0)
		ptbasemul(&P384, &r, d);
	else if(strcmp(what, "ptmul256") == 0){
		ptbase(&P256, &g);
		ptmul(&P256, &r, d, &g);
	}else if(strcmp(what, "ptmul384") == 0){
		ptbase(&P384, &g);
		ptmul(&P384, &r, d, &g);
	}else if(strcmp(what, "ecdh256") == 0)
		p256_ecdh(s, d, &A);
	else if(strcmp(what, "ecdh384") == 0)
		p384_ecdh(s, d, &A3);
	else{
		secretrng = 1;	/* the nonce, the new private key */
		if(strcmp(what, "sign256") == 0)
			p256_ecdsa_sign(sig, d, h, 32);
		else if(strcmp(what, "sign384") == 0)
			p384_ecdsa_sign(sig, d, h, 48);
		else if(strcmp(what, "keygen256") == 0)
			p256_keygen(s, &A);
		else if(strcmp(what, "keygen384") == 0)
			p384_keygen(s, &A3);
		else{
			fprintf(stderr, "ct: unknown %s\n", what);
			return 2;
		}
	}
	sink(&r, sizeof r);
	sink(s, sizeof s);
	sink(sig, sizeof sig);
	return 0;
}

int
main(int argc, char **argv)
{
	if(argc == 3 && strcmp(argv[1], "ct") == 0)
		return ct(argv[2]);
	if(argc == 2 && strcmp(argv[1], "operands") == 0){
		operands(&P256, "P-256");
		operands(&P384, "P-384");
		return fails != 0;
	}
	if(argc != 2){
		fprintf(stderr, "usage: ecctest vectors.txt | ecctest operands | ecctest ct what\n");
		return 2;
	}
	vectors(argv[1]);
	edgecases(&P256, "P-256");
	edgecases(&P384, "P-384");
	basetable(&P256, "P-256");
	basetable(&P384, "P-384");
	roundtrips();
	badpoints();
	badkeys();
	rfc6979();
	stuck();
	scripted();
	timing();
	if(fails){
		printf("%d FAILED\n", fails);
		return 1;
	}
	printf("ALL PASS\n");
	return 0;
}
