/*
 * Ed25519 signature algorithm implementation for Inferno keyring
 *
 * Ed25519 provides 128-bit security with fixed-size keys:
 * - Secret key: 64 bytes (32-byte seed + 32-byte public key)
 * - Public key: 32 bytes
 * - Signature: 64 bytes
 *
 * This implementation uses the reference Ed25519 from SUPERCOP/ref10
 * with modifications for Inferno's keyring interface.
 */

#include <lib9.h>
#include <dit.h>
#include <kernel.h>
#include <isa.h>
#include "interp.h"
#include "../libinterp/keyringif.h"
#include "mp.h"
#include "libsec.h"
#include "keys.h"

/*
 * R here is the signature's curve point, as RFC 8032 names it, never the
 * Dis VM's registers -- which interp.h makes a macro on the native kernel.
 */
#undef R

/*
 * Ed25519 constants
 */
enum {
	Ed25519SecretKeyLen = 64,	/* seed (32) + public key (32) */
	Ed25519PublicKeyLen = 32,
	Ed25519SignatureLen = 64,
	Ed25519SeedLen = 32
};

/*
 * Ed25519 key structures
 */
typedef struct Ed25519priv Ed25519priv;
typedef struct Ed25519pub Ed25519pub;
typedef struct Ed25519sig Ed25519sig;

struct Ed25519priv {
	uchar	seed[Ed25519SeedLen];		/* 32-byte seed */
	uchar	pk[Ed25519PublicKeyLen];	/* derived public key */
};

struct Ed25519pub {
	uchar	key[Ed25519PublicKeyLen];
};

struct Ed25519sig {
	uchar	sig[Ed25519SignatureLen];
};

/*
 * Forward declarations for Ed25519 core operations
 * These are implemented at the bottom of this file using the ref10 algorithm
 */
static void ed25519_create_keypair(uchar *pk, uchar *sk, const uchar *seed);
static void ed25519_sign(uchar *sig, const uchar *m, ulong mlen, const uchar *sk);
static int ed25519_verify(const uchar *sig, const uchar *m, ulong mlen, const uchar *pk);

/*
 * Allocation functions
 */
static Ed25519priv*
ed25519privalloc(void)
{
	Ed25519priv *k;
	k = malloc(sizeof(Ed25519priv));
	if(k == nil)
		return nil;
	memset(k, 0, sizeof(Ed25519priv));
	return k;
}

static Ed25519pub*
ed25519puballoc(void)
{
	Ed25519pub *k;
	k = malloc(sizeof(Ed25519pub));
	if(k == nil)
		return nil;
	memset(k, 0, sizeof(Ed25519pub));
	return k;
}

static Ed25519sig*
ed25519sigalloc(void)
{
	Ed25519sig *s;
	s = malloc(sizeof(Ed25519sig));
	if(s == nil)
		return nil;
	memset(s, 0, sizeof(Ed25519sig));
	return s;
}

/*
 * Free functions
 */
static void
ed25519privfree(Ed25519priv *k)
{
	if(k == nil)
		return;
	secureZero(k, sizeof(Ed25519priv));	/* clear secret key */
	free(k);
}

static void
ed25519pubfree(Ed25519pub *k)
{
	free(k);
}

static void
ed25519sigfree(Ed25519sig *s)
{
	free(s);
}

/*
 * Attribute lists for serialization
 */
static char* pkattr[] = { "pk", nil };
static char* skattr[] = { "seed", "pk", nil };
static char* sigattr[] = { "sig", nil };

/*
 * Base64 encoding/decoding for fixed-size byte arrays
 */
static int
bytes2base64(uchar *bytes, int len, char *buf, int buflen)
{
	int n;
	n = enc64(buf, buflen, bytes, len);
	if(n > 0 && n < buflen)
		buf[n++] = '\n';
	buf[n] = 0;
	return n;
}

static int
base64tobytes(char *str, uchar *bytes, int len, char **strp)
{
	char *p;
	int n;

	for(p = str; *p && *p != '\n'; p++)
		;
	n = dec64(bytes, len, str, p - str);
	if(strp){
		if(*p)
			p++;
		*strp = p;
	}
	return n;
}

/*
 * String to key conversions
 */
static void*
ed25519_str2sk(char *str, char **strp)
{
	Ed25519priv *k;
	char *p;
	int n;

	k = ed25519privalloc();
	if(k == nil)
		return nil;

	/* Read seed */
	n = base64tobytes(str, k->seed, Ed25519SeedLen, &p);
	if(n != Ed25519SeedLen){
		ed25519privfree(k);
		return nil;
	}

	/* Read public key */
	n = base64tobytes(p, k->pk, Ed25519PublicKeyLen, &p);
	if(n != Ed25519PublicKeyLen){
		ed25519privfree(k);
		return nil;
	}

	/*
	 * the public half must be the seed's: signing hashes it into the
	 * signature, and a key file with another's public half in it
	 * made signatures from which the secret scalar follows
	 */
	{
		uchar pk[Ed25519PublicKeyLen], sk[Ed25519SecretKeyLen];
		int i, diff;

		ed25519_create_keypair(pk, sk, k->seed);
		diff = 0;
		for(i = 0; i < Ed25519PublicKeyLen; i++)
			diff |= pk[i] ^ k->pk[i];
		secureZero(sk, sizeof(sk));
		if(diff != 0){
			ed25519privfree(k);
			return nil;
		}
	}

	if(strp)
		*strp = p;

	return k;
}

static void*
ed25519_str2pk(char *str, char **strp)
{
	Ed25519pub *k;
	char *p;
	int n;

	k = ed25519puballoc();
	if(k == nil)
		return nil;

	n = base64tobytes(str, k->key, Ed25519PublicKeyLen, &p);
	if(n != Ed25519PublicKeyLen){
		ed25519pubfree(k);
		return nil;
	}

	if(strp)
		*strp = p;

	return k;
}

static void*
ed25519_str2sig(char *str, char **strp)
{
	Ed25519sig *s;
	char *p;
	int n;

	s = ed25519sigalloc();
	if(s == nil)
		return nil;

	n = base64tobytes(str, s->sig, Ed25519SignatureLen, &p);
	if(n != Ed25519SignatureLen){
		ed25519sigfree(s);
		return nil;
	}

	if(strp)
		*strp = p;

	return s;
}

/*
 * Key to string conversions
 */
static int
ed25519_sk2str(void *vk, char *buf, int len)
{
	Ed25519priv *k = (Ed25519priv*)vk;
	char *cp = buf;
	char *ep = buf + len - 1;

	cp += bytes2base64(k->seed, Ed25519SeedLen, cp, ep - cp);
	cp += bytes2base64(k->pk, Ed25519PublicKeyLen, cp, ep - cp);
	*cp = 0;

	return cp - buf;
}

static int
ed25519_pk2str(void *vk, char *buf, int len)
{
	Ed25519pub *k = (Ed25519pub*)vk;
	char *cp = buf;
	char *ep = buf + len - 1;

	cp += bytes2base64(k->key, Ed25519PublicKeyLen, cp, ep - cp);
	*cp = 0;

	return cp - buf;
}

static int
ed25519_sig2str(void *vs, char *buf, int len)
{
	Ed25519sig *s = (Ed25519sig*)vs;
	char *cp = buf;
	char *ep = buf + len - 1;

	cp += bytes2base64(s->sig, Ed25519SignatureLen, cp, ep - cp);
	*cp = 0;

	return cp - buf;
}

/*
 * Convert secret key to public key
 */
static void*
ed25519_sk2pk(void *vs)
{
	Ed25519priv *sk = (Ed25519priv*)vs;
	Ed25519pub *pk;

	pk = ed25519puballoc();
	if(pk == nil)
		return nil;

	memmove(pk->key, sk->pk, Ed25519PublicKeyLen);

	return pk;
}

/*
 * Generate a new keypair
 * The 'len' parameter is ignored for Ed25519 (fixed key size)
 */
static void*
ed25519_gen(int len)
{
	Ed25519priv *k;
	uchar sk[Ed25519SecretKeyLen];

	USED(len);

	k = ed25519privalloc();
	if(k == nil)
		return nil;

	/* Generate random seed */
	genrandom(k->seed, Ed25519SeedLen);

	/* Derive keypair from seed */
	ed25519_create_keypair(k->pk, sk, k->seed);
	secureZero(sk, sizeof(sk));	/* it holds the seed */

	return k;
}

/*
 * Generate a new keypair from an existing public key
 * For Ed25519, this just generates a new independent keypair
 * (there's no parameter sharing like in ElGamal/DH)
 */
static void*
ed25519_genfrompk(void *vpub)
{
	USED(vpub);
	return ed25519_gen(0);
}

/*
 * Sign bytes.  Ed25519 signs a message; Keyring's interface gives it a
 * digest, which is signed as the message, at its full length.
 */
static void*
ed25519_signb(uchar *m, int n, void *key)
{
	Ed25519priv *sk = (Ed25519priv*)key;
	Ed25519sig *sig;
	uchar fullsk[Ed25519SecretKeyLen];

	sig = ed25519sigalloc();
	if(sig == nil)
		return nil;

	/* Create full secret key: seed || public key */
	memmove(fullsk, sk->seed, Ed25519SeedLen);
	memmove(fullsk + Ed25519SeedLen, sk->pk, Ed25519PublicKeyLen);

	ed25519_sign(sig->sig, m, n, fullsk);

	secureZero(fullsk, sizeof(fullsk));
	return sig;
}

static int
ed25519_verifyb(uchar *m, int n, void *vsig, void *vkey)
{
	Ed25519pub *pk = (Ed25519pub*)vkey;
	Ed25519sig *sig = (Ed25519sig*)vsig;

	return ed25519_verify(sig->sig, m, n, pk->key);
}

/*
 * Sign a number (Keyring's signm): its bytes, most significant first,
 * with no leading zero.
 */
static void*
ed25519_sign_hash(mpint *mp, void *key)
{
	uchar hash[SHA512dlen];
	void *sig;
	int n;

	n = mptobe(mp, hash, sizeof(hash), nil);
	if(n < 0)
		return nil;
	sig = ed25519_signb(hash, n, key);
	secureZero(hash, sizeof(hash));
	return sig;
}

static int
ed25519_verify_hash(mpint *mp, void *vsig, void *vkey)
{
	uchar hash[SHA512dlen];
	int n, ok;

	n = mptobe(mp, hash, sizeof(hash), nil);
	if(n < 0)
		return 0;
	ok = ed25519_verifyb(hash, n, vsig, vkey);
	secureZero(hash, sizeof(hash));
	return ok;
}

/*
 * Free functions for SigAlgVec
 */
static void
ed25519_freepub(void *a)
{
	ed25519pubfree((Ed25519pub*)a);
}

static void
ed25519_freepriv(void *a)
{
	ed25519privfree((Ed25519priv*)a);
}

static void
ed25519_freesig(void *a)
{
	ed25519sigfree((Ed25519sig*)a);
}

/*
 * Raw Ed25519 sign/verify/pubkey for RFC 8032 testing via Keyring module
 */
void
ed25519_raw_sign(uchar sig[64], const uchar seed[32], const uchar *msg, ulong msglen)
{
	uchar sk[64], pk[32];
	ed25519_create_keypair(pk, sk, seed);
	ed25519_sign(sig, msg, msglen, sk);
	secureZero(sk, sizeof(sk));
	secureZero(pk, sizeof(pk));	/* public, and all the same made from the seed: nothing of it is left */
}

int
ed25519_raw_verify(const uchar sig[64], const uchar pk[32], const uchar *msg, ulong msglen)
{
	return ed25519_verify(sig, msg, msglen, pk);
}

void
ed25519_raw_pubkey(uchar pk[32], const uchar seed[32])
{
	uchar sk[64];
	ed25519_create_keypair(pk, sk, seed);
	secureZero(sk, sizeof(sk));
}

/*
 * Initialize and return the Ed25519 signature algorithm vector
 */
SigAlgVec*
ed25519init(void)
{
	SigAlgVec *vec;

	vec = malloc(sizeof(SigAlgVec));
	if(vec == nil)
		return nil;

	vec->name = "ed25519";

	vec->pkattr = pkattr;
	vec->skattr = skattr;
	vec->sigattr = sigattr;

	vec->str2sk = ed25519_str2sk;
	vec->str2pk = ed25519_str2pk;
	vec->str2sig = ed25519_str2sig;

	vec->sk2str = ed25519_sk2str;
	vec->pk2str = ed25519_pk2str;
	vec->sig2str = ed25519_sig2str;

	vec->sk2pk = ed25519_sk2pk;

	vec->gensk = ed25519_gen;
	vec->genskfrompk = ed25519_genfrompk;
	vec->sign = ed25519_sign_hash;
	vec->verify = ed25519_verify_hash;
	vec->signb = ed25519_signb;
	vec->verifyb = ed25519_verifyb;

	vec->skfree = ed25519_freepriv;
	vec->pkfree = ed25519_freepub;
	vec->sigfree = ed25519_freesig;

	return vec;
}

/*
 * ============================================================================
 * Ed25519 Core Implementation (based on ref10 from SUPERCOP)
 * ============================================================================
 *
 * This is a self-contained Ed25519 implementation.
 * The code below implements the Ed25519 signature scheme as specified in:
 *   https://ed25519.cr.yp.to/
 *
 * Based on the reference implementation from SUPERCOP with modifications
 * for portability and integration with Inferno's build system.
 */

typedef vlong i64;
typedef uvlong u64;
typedef int i32;
typedef uint u32;

/* Field element representation: 10 limbs of ~25.5 bits each */
typedef i32 fe[10];

/* Group element representations */
typedef struct {
	fe X;
	fe Y;
	fe Z;
} ge_p2;

typedef struct {
	fe X;
	fe Y;
	fe Z;
	fe T;
} ge_p3;

typedef struct {
	fe X;
	fe Y;
	fe Z;
	fe T;
} ge_p1p1;

typedef struct {
	fe yplusx;
	fe yminusx;
	fe xy2d;
} ge_precomp;

typedef struct {
	fe YplusX;
	fe YminusX;
	fe Z;
	fe T2d;
} ge_cached;

/*
 * carry times two to the n.  ref10 writes it "carry << n", and a carry
 * out of a signed limb is negative half the time: a left shift of a
 * negative value, which C leaves undefined (C11 6.5.7).  The compilers
 * in use shift all the same, but one may reason from "carry is not
 * negative".  The product is defined, and is compiled to the shift.
 */
#define SHL(x, n)	((x) * ((i64)1 << (n)))

/*
 * Load/store functions
 */
static u64
load_3(const uchar *in)
{
	u64 result;
	result = (u64)in[0];
	result |= ((u64)in[1]) << 8;
	result |= ((u64)in[2]) << 16;
	return result;
}

static u64
load_4(const uchar *in)
{
	u64 result;
	result = (u64)in[0];
	result |= ((u64)in[1]) << 8;
	result |= ((u64)in[2]) << 16;
	result |= ((u64)in[3]) << 24;
	return result;
}

/*
 * Field arithmetic
 */
static void
fe_0(fe h)
{
	int i;
	for(i = 0; i < 10; i++)
		h[i] = 0;
}

static void
fe_1(fe h)
{
	h[0] = 1;
	h[1] = 0;
	h[2] = 0;
	h[3] = 0;
	h[4] = 0;
	h[5] = 0;
	h[6] = 0;
	h[7] = 0;
	h[8] = 0;
	h[9] = 0;
}

static void
fe_copy(fe h, const fe f)
{
	int i;
	for(i = 0; i < 10; i++)
		h[i] = f[i];
}

static void
fe_neg(fe h, const fe f)
{
	int i;
	for(i = 0; i < 10; i++)
		h[i] = -f[i];
}

static void
fe_add(fe h, const fe f, const fe g)
{
	int i;
	for(i = 0; i < 10; i++)
		h[i] = f[i] + g[i];
}

static void
fe_sub(fe h, const fe f, const fe g)
{
	int i;
	for(i = 0; i < 10; i++)
		h[i] = f[i] - g[i];
}

static void
fe_frombytes(fe h, const uchar *s)
{
	i64 h0 = load_4(s);
	i64 h1 = load_3(s + 4) << 6;
	i64 h2 = load_3(s + 7) << 5;
	i64 h3 = load_3(s + 10) << 3;
	i64 h4 = load_3(s + 13) << 2;
	i64 h5 = load_4(s + 16);
	i64 h6 = load_3(s + 20) << 7;
	i64 h7 = load_3(s + 23) << 5;
	i64 h8 = load_3(s + 26) << 4;
	i64 h9 = (load_3(s + 29) & 8388607) << 2;
	i64 carry0, carry1, carry2, carry3, carry4;
	i64 carry5, carry6, carry7, carry8, carry9;

	carry9 = (h9 + (i64)(1 << 24)) >> 25; h0 += carry9 * 19; h9 -= SHL(carry9, 25);
	carry1 = (h1 + (i64)(1 << 24)) >> 25; h2 += carry1; h1 -= SHL(carry1, 25);
	carry3 = (h3 + (i64)(1 << 24)) >> 25; h4 += carry3; h3 -= SHL(carry3, 25);
	carry5 = (h5 + (i64)(1 << 24)) >> 25; h6 += carry5; h5 -= SHL(carry5, 25);
	carry7 = (h7 + (i64)(1 << 24)) >> 25; h8 += carry7; h7 -= SHL(carry7, 25);

	carry0 = (h0 + (i64)(1 << 25)) >> 26; h1 += carry0; h0 -= SHL(carry0, 26);
	carry2 = (h2 + (i64)(1 << 25)) >> 26; h3 += carry2; h2 -= SHL(carry2, 26);
	carry4 = (h4 + (i64)(1 << 25)) >> 26; h5 += carry4; h4 -= SHL(carry4, 26);
	carry6 = (h6 + (i64)(1 << 25)) >> 26; h7 += carry6; h6 -= SHL(carry6, 26);
	carry8 = (h8 + (i64)(1 << 25)) >> 26; h9 += carry8; h8 -= SHL(carry8, 26);

	h[0] = (i32)h0;
	h[1] = (i32)h1;
	h[2] = (i32)h2;
	h[3] = (i32)h3;
	h[4] = (i32)h4;
	h[5] = (i32)h5;
	h[6] = (i32)h6;
	h[7] = (i32)h7;
	h[8] = (i32)h8;
	h[9] = (i32)h9;
}

static void
fe_reduce(fe h, const fe f)
{
	i32 h0 = f[0];
	i32 h1 = f[1];
	i32 h2 = f[2];
	i32 h3 = f[3];
	i32 h4 = f[4];
	i32 h5 = f[5];
	i32 h6 = f[6];
	i32 h7 = f[7];
	i32 h8 = f[8];
	i32 h9 = f[9];
	i32 q;
	i32 carry0, carry1, carry2, carry3, carry4;
	i32 carry5, carry6, carry7, carry8, carry9;

	q = (19 * h9 + (((i32)1) << 24)) >> 25;
	q = (h0 + q) >> 26;
	q = (h1 + q) >> 25;
	q = (h2 + q) >> 26;
	q = (h3 + q) >> 25;
	q = (h4 + q) >> 26;
	q = (h5 + q) >> 25;
	q = (h6 + q) >> 26;
	q = (h7 + q) >> 25;
	q = (h8 + q) >> 26;
	q = (h9 + q) >> 25;

	h0 += 19 * q;

	carry0 = h0 >> 26; h1 += carry0; h0 -= SHL(carry0, 26);
	carry1 = h1 >> 25; h2 += carry1; h1 -= SHL(carry1, 25);
	carry2 = h2 >> 26; h3 += carry2; h2 -= SHL(carry2, 26);
	carry3 = h3 >> 25; h4 += carry3; h3 -= SHL(carry3, 25);
	carry4 = h4 >> 26; h5 += carry4; h4 -= SHL(carry4, 26);
	carry5 = h5 >> 25; h6 += carry5; h5 -= SHL(carry5, 25);
	carry6 = h6 >> 26; h7 += carry6; h6 -= SHL(carry6, 26);
	carry7 = h7 >> 25; h8 += carry7; h7 -= SHL(carry7, 25);
	carry8 = h8 >> 26; h9 += carry8; h8 -= SHL(carry8, 26);
	carry9 = h9 >> 25; h9 -= SHL(carry9, 25);

	h[0] = h0;
	h[1] = h1;
	h[2] = h2;
	h[3] = h3;
	h[4] = h4;
	h[5] = h5;
	h[6] = h6;
	h[7] = h7;
	h[8] = h8;
	h[9] = h9;
}

static void
fe_tobytes(uchar *s, const fe h)
{
	fe t;
	fe_reduce(t, h);

	s[0] = (uchar)(t[0]);
	s[1] = (uchar)(t[0] >> 8);
	s[2] = (uchar)(t[0] >> 16);
	s[3] = (uchar)((t[0] >> 24) | ((u32)t[1] << 2));
	s[4] = (uchar)(t[1] >> 6);
	s[5] = (uchar)(t[1] >> 14);
	s[6] = (uchar)((t[1] >> 22) | ((u32)t[2] << 3));
	s[7] = (uchar)(t[2] >> 5);
	s[8] = (uchar)(t[2] >> 13);
	s[9] = (uchar)((t[2] >> 21) | ((u32)t[3] << 5));
	s[10] = (uchar)(t[3] >> 3);
	s[11] = (uchar)(t[3] >> 11);
	s[12] = (uchar)((t[3] >> 19) | ((u32)t[4] << 6));
	s[13] = (uchar)(t[4] >> 2);
	s[14] = (uchar)(t[4] >> 10);
	s[15] = (uchar)(t[4] >> 18);
	s[16] = (uchar)(t[5]);
	s[17] = (uchar)(t[5] >> 8);
	s[18] = (uchar)(t[5] >> 16);
	s[19] = (uchar)((t[5] >> 24) | ((u32)t[6] << 1));
	s[20] = (uchar)(t[6] >> 7);
	s[21] = (uchar)(t[6] >> 15);
	s[22] = (uchar)((t[6] >> 23) | ((u32)t[7] << 3));
	s[23] = (uchar)(t[7] >> 5);
	s[24] = (uchar)(t[7] >> 13);
	s[25] = (uchar)((t[7] >> 21) | ((u32)t[8] << 4));
	s[26] = (uchar)(t[8] >> 4);
	s[27] = (uchar)(t[8] >> 12);
	s[28] = (uchar)((t[8] >> 20) | ((u32)t[9] << 6));
	s[29] = (uchar)(t[9] >> 2);
	s[30] = (uchar)(t[9] >> 10);
	s[31] = (uchar)(t[9] >> 18);
}

/*
 * a + x*y, by SMADDL on arm64.  Left to C the compilers widen x and y
 * and use MUL, which a Cortex-A53 does a cycle faster when the upper
 * half of a number is 0: when a limb is not below 0, so that the time
 * was the signs of the limbs, and the same for a key each time.
 */
static i64
mla(i64 a, i32 x, i32 y)
{
#if defined(__aarch64__) && (defined(__GNUC__) || defined(__clang__))
	__asm__("smaddl %0, %w1, %w2, %0" : "+r"(a) : "r"(x), "r"(y));
	return a;
#else
	return a + (i64)x*y;
#endif
}

/*
 * h = f*g.  |f|, |g| < 1.65*2^26 for the even limbs, 1.65*2^25 for the
 * odd (19 times one of g's is then an i32): sums of three of fe_mul's
 * or fe_sq2's, whose limbs are within 1.01*2^25 and 1.01*2^24.
 */
static void
fe_mul(fe h, const fe f, const fe g)
{
	i32 f0 = f[0], f1 = f[1], f2 = f[2], f3 = f[3], f4 = f[4];
	i32 f5 = f[5], f6 = f[6], f7 = f[7], f8 = f[8], f9 = f[9];
	i32 g0 = g[0], g1 = g[1], g2 = g[2], g3 = g[3], g4 = g[4];
	i32 g5 = g[5], g6 = g[6], g7 = g[7], g8 = g[8], g9 = g[9];
	i32 g1_19 = 19 * g1, g2_19 = 19 * g2, g3_19 = 19 * g3;
	i32 g4_19 = 19 * g4, g5_19 = 19 * g5, g6_19 = 19 * g6;
	i32 g7_19 = 19 * g7, g8_19 = 19 * g8, g9_19 = 19 * g9;
	i32 f1_2 = 2 * f1, f3_2 = 2 * f3, f5_2 = 2 * f5;
	i32 f7_2 = 2 * f7, f9_2 = 2 * f9;
	i64 h0, h1, h2, h3, h4, h5, h6, h7, h8, h9;
	i64 carry0, carry1, carry2, carry3, carry4;
	i64 carry5, carry6, carry7, carry8, carry9;

	h0 = mla(0, f0, g0); h0 = mla(h0, f1_2, g9_19); h0 = mla(h0, f2, g8_19);
	h0 = mla(h0, f3_2, g7_19); h0 = mla(h0, f4, g6_19); h0 = mla(h0, f5_2, g5_19);
	h0 = mla(h0, f6, g4_19); h0 = mla(h0, f7_2, g3_19); h0 = mla(h0, f8, g2_19);
	h0 = mla(h0, f9_2, g1_19);
	h1 = mla(0, f0, g1); h1 = mla(h1, f1, g0); h1 = mla(h1, f2, g9_19);
	h1 = mla(h1, f3, g8_19); h1 = mla(h1, f4, g7_19); h1 = mla(h1, f5, g6_19);
	h1 = mla(h1, f6, g5_19); h1 = mla(h1, f7, g4_19); h1 = mla(h1, f8, g3_19);
	h1 = mla(h1, f9, g2_19);
	h2 = mla(0, f0, g2); h2 = mla(h2, f1_2, g1); h2 = mla(h2, f2, g0);
	h2 = mla(h2, f3_2, g9_19); h2 = mla(h2, f4, g8_19); h2 = mla(h2, f5_2, g7_19);
	h2 = mla(h2, f6, g6_19); h2 = mla(h2, f7_2, g5_19); h2 = mla(h2, f8, g4_19);
	h2 = mla(h2, f9_2, g3_19);
	h3 = mla(0, f0, g3); h3 = mla(h3, f1, g2); h3 = mla(h3, f2, g1);
	h3 = mla(h3, f3, g0); h3 = mla(h3, f4, g9_19); h3 = mla(h3, f5, g8_19);
	h3 = mla(h3, f6, g7_19); h3 = mla(h3, f7, g6_19); h3 = mla(h3, f8, g5_19);
	h3 = mla(h3, f9, g4_19);
	h4 = mla(0, f0, g4); h4 = mla(h4, f1_2, g3); h4 = mla(h4, f2, g2);
	h4 = mla(h4, f3_2, g1); h4 = mla(h4, f4, g0); h4 = mla(h4, f5_2, g9_19);
	h4 = mla(h4, f6, g8_19); h4 = mla(h4, f7_2, g7_19); h4 = mla(h4, f8, g6_19);
	h4 = mla(h4, f9_2, g5_19);
	h5 = mla(0, f0, g5); h5 = mla(h5, f1, g4); h5 = mla(h5, f2, g3);
	h5 = mla(h5, f3, g2); h5 = mla(h5, f4, g1); h5 = mla(h5, f5, g0);
	h5 = mla(h5, f6, g9_19); h5 = mla(h5, f7, g8_19); h5 = mla(h5, f8, g7_19);
	h5 = mla(h5, f9, g6_19);
	h6 = mla(0, f0, g6); h6 = mla(h6, f1_2, g5); h6 = mla(h6, f2, g4);
	h6 = mla(h6, f3_2, g3); h6 = mla(h6, f4, g2); h6 = mla(h6, f5_2, g1);
	h6 = mla(h6, f6, g0); h6 = mla(h6, f7_2, g9_19); h6 = mla(h6, f8, g8_19);
	h6 = mla(h6, f9_2, g7_19);
	h7 = mla(0, f0, g7); h7 = mla(h7, f1, g6); h7 = mla(h7, f2, g5);
	h7 = mla(h7, f3, g4); h7 = mla(h7, f4, g3); h7 = mla(h7, f5, g2);
	h7 = mla(h7, f6, g1); h7 = mla(h7, f7, g0); h7 = mla(h7, f8, g9_19);
	h7 = mla(h7, f9, g8_19);
	h8 = mla(0, f0, g8); h8 = mla(h8, f1_2, g7); h8 = mla(h8, f2, g6);
	h8 = mla(h8, f3_2, g5); h8 = mla(h8, f4, g4); h8 = mla(h8, f5_2, g3);
	h8 = mla(h8, f6, g2); h8 = mla(h8, f7_2, g1); h8 = mla(h8, f8, g0);
	h8 = mla(h8, f9_2, g9_19);
	h9 = mla(0, f0, g9); h9 = mla(h9, f1, g8); h9 = mla(h9, f2, g7);
	h9 = mla(h9, f3, g6); h9 = mla(h9, f4, g5); h9 = mla(h9, f5, g4);
	h9 = mla(h9, f6, g3); h9 = mla(h9, f7, g2); h9 = mla(h9, f8, g1);
	h9 = mla(h9, f9, g0);

	carry0 = (h0 + (i64)(1 << 25)) >> 26; h1 += carry0; h0 -= SHL(carry0, 26);
	carry4 = (h4 + (i64)(1 << 25)) >> 26; h5 += carry4; h4 -= SHL(carry4, 26);
	carry1 = (h1 + (i64)(1 << 24)) >> 25; h2 += carry1; h1 -= SHL(carry1, 25);
	carry5 = (h5 + (i64)(1 << 24)) >> 25; h6 += carry5; h5 -= SHL(carry5, 25);
	carry2 = (h2 + (i64)(1 << 25)) >> 26; h3 += carry2; h2 -= SHL(carry2, 26);
	carry6 = (h6 + (i64)(1 << 25)) >> 26; h7 += carry6; h6 -= SHL(carry6, 26);
	carry3 = (h3 + (i64)(1 << 24)) >> 25; h4 += carry3; h3 -= SHL(carry3, 25);
	carry7 = (h7 + (i64)(1 << 24)) >> 25; h8 += carry7; h7 -= SHL(carry7, 25);
	carry4 = (h4 + (i64)(1 << 25)) >> 26; h5 += carry4; h4 -= SHL(carry4, 26);
	carry8 = (h8 + (i64)(1 << 25)) >> 26; h9 += carry8; h8 -= SHL(carry8, 26);
	carry9 = (h9 + (i64)(1 << 24)) >> 25; h0 += carry9 * 19; h9 -= SHL(carry9, 25);
	carry0 = (h0 + (i64)(1 << 25)) >> 26; h1 += carry0; h0 -= SHL(carry0, 26);

	h[0] = (i32)h0; h[1] = (i32)h1; h[2] = (i32)h2; h[3] = (i32)h3; h[4] = (i32)h4;
	h[5] = (i32)h5; h[6] = (i32)h6; h[7] = (i32)h7; h[8] = (i32)h8; h[9] = (i32)h9;
}

static void
fe_sq(fe h, const fe f)
{
	fe_mul(h, f, f);
}

/* h = 2*f*f, carried: ge_p2_dbl takes a difference from it before it multiplies */
static void
fe_sq2(fe h, const fe f)
{
	static const uchar bits[10] = { 26, 25, 26, 25, 26, 25, 26, 25, 26, 25 };
	i32 c[10];
	int i;

	fe_sq(h, f);
	for(i = 0; i < 10; i++){
		h[i] *= 2;
		c[i] = (h[i] + (1 << (bits[i]-1))) >> bits[i];
		h[i] -= c[i] * (1 << bits[i]);
	}
	h[0] += 19 * c[9];
	for(i = 1; i < 10; i++)
		h[i] += c[i-1];
}

static void
fe_invert(fe out, const fe z)
{
	fe t0, t1, t2, t3;
	int i;

	fe_sq(t0, z);
	fe_sq(t1, t0);
	fe_sq(t1, t1);
	fe_mul(t1, z, t1);
	fe_mul(t0, t0, t1);
	fe_sq(t2, t0);
	fe_mul(t1, t1, t2);
	fe_sq(t2, t1);
	for(i = 0; i < 4; i++)
		fe_sq(t2, t2);
	fe_mul(t1, t2, t1);
	fe_sq(t2, t1);
	for(i = 0; i < 9; i++)
		fe_sq(t2, t2);
	fe_mul(t2, t2, t1);
	fe_sq(t3, t2);
	for(i = 0; i < 19; i++)
		fe_sq(t3, t3);
	fe_mul(t2, t3, t2);
	fe_sq(t2, t2);
	for(i = 0; i < 9; i++)
		fe_sq(t2, t2);
	fe_mul(t1, t2, t1);
	fe_sq(t2, t1);
	for(i = 0; i < 49; i++)
		fe_sq(t2, t2);
	fe_mul(t2, t2, t1);
	fe_sq(t3, t2);
	for(i = 0; i < 99; i++)
		fe_sq(t3, t3);
	fe_mul(t2, t3, t2);
	fe_sq(t2, t2);
	for(i = 0; i < 49; i++)
		fe_sq(t2, t2);
	fe_mul(t1, t2, t1);
	fe_sq(t1, t1);
	for(i = 0; i < 4; i++)
		fe_sq(t1, t1);
	fe_mul(out, t1, t0);
}

static void
fe_pow22523(fe out, const fe z)
{
	fe t0, t1, t2;
	int i;

	fe_sq(t0, z);
	fe_sq(t1, t0);
	fe_sq(t1, t1);
	fe_mul(t1, z, t1);
	fe_mul(t0, t0, t1);
	fe_sq(t0, t0);
	fe_mul(t0, t1, t0);
	fe_sq(t1, t0);
	for(i = 0; i < 4; i++)
		fe_sq(t1, t1);
	fe_mul(t0, t1, t0);
	fe_sq(t1, t0);
	for(i = 0; i < 9; i++)
		fe_sq(t1, t1);
	fe_mul(t1, t1, t0);
	fe_sq(t2, t1);
	for(i = 0; i < 19; i++)
		fe_sq(t2, t2);
	fe_mul(t1, t2, t1);
	fe_sq(t1, t1);
	for(i = 0; i < 9; i++)
		fe_sq(t1, t1);
	fe_mul(t0, t1, t0);
	fe_sq(t1, t0);
	for(i = 0; i < 49; i++)
		fe_sq(t1, t1);
	fe_mul(t1, t1, t0);
	fe_sq(t2, t1);
	for(i = 0; i < 99; i++)
		fe_sq(t2, t2);
	fe_mul(t1, t2, t1);
	fe_sq(t1, t1);
	for(i = 0; i < 49; i++)
		fe_sq(t1, t1);
	fe_mul(t0, t1, t0);
	fe_sq(t0, t0);
	fe_sq(t0, t0);
	fe_mul(out, t0, z);
}

static int
fe_isnegative(const fe f)
{
	uchar s[32];
	fe_tobytes(s, f);
	return s[0] & 1;
}

static int
fe_isnonzero(const fe f)
{
	uchar s[32];
	int i;
	uchar r = 0;

	fe_tobytes(s, f);
	for(i = 0; i < 32; i++)
		r |= s[i];
	return r != 0;
}

/*
 * Constant d = -121665/121666 mod p
 * Using non-negative limbs for compatibility with fe_reduce
 */
static const fe d = {
	56195235, 13857412, 51736253, 6949390, 114729,
	24766616, 60832955, 30306712, 48412415, 21499315
};

/* 2*d - also using non-negative limbs */
static const fe d2 = {
	45281625, 27714825, 36363642, 13898781, 229458,
	15978800, 54557047, 27058993, 29715967, 9444199
};

/* sqrt(-1) - using non-negative limbs */
static const fe sqrtm1 = {
	34513072, 25610706, 9377949, 3500415, 12389472,
	33281959, 41962654, 31548777, 326685, 11406482
};

/*
 * Group element operations
 */
static void
ge_p3_0(ge_p3 *h)
{
	fe_0(h->X);
	fe_1(h->Y);
	fe_1(h->Z);
	fe_0(h->T);
}

static void
ge_p3_tobytes(uchar *s, const ge_p3 *h)
{
	fe recip, x, y;

	fe_invert(recip, h->Z);
	fe_mul(x, h->X, recip);
	fe_mul(y, h->Y, recip);
	fe_tobytes(s, y);
	s[31] ^= fe_isnegative(x) << 7;
}

static int
ge_frombytes_negate_vartime(ge_p3 *h, const uchar *s)
{
	fe u, v, v3, vxx, check;
	uchar yb[32];
	int i, diff;

	fe_frombytes(h->Y, s);

	/*
	 * RFC 8032 5.1.3: a y that is not below p is no point's
	 * encoding (fe_frombytes takes it mod p, so the key had two
	 * encodings), and neither is x = 0 with the sign bit set
	 * (below).  The key is public: nothing here need hide it.
	 */
	fe_tobytes(yb, h->Y);
	diff = (yb[31] ^ s[31]) & 0x7f;
	for(i = 0; i < 31; i++)
		diff |= yb[i] ^ s[i];
	if(diff != 0)
		return -1;

	fe_1(h->Z);
	fe_sq(u, h->Y);
	fe_mul(v, u, d);
	fe_sub(u, u, h->Z);
	fe_add(v, v, h->Z);

	fe_sq(v3, v);
	fe_mul(v3, v3, v);
	fe_sq(h->X, v3);
	fe_mul(h->X, h->X, v);
	fe_mul(h->X, h->X, u);

	fe_pow22523(h->X, h->X);
	fe_mul(h->X, h->X, v3);
	fe_mul(h->X, h->X, u);

	fe_sq(vxx, h->X);
	fe_mul(vxx, vxx, v);
	fe_sub(check, vxx, u);
	if(fe_isnonzero(check)){
		fe_add(check, vxx, u);
		if(fe_isnonzero(check))
			return -1;
		fe_mul(h->X, h->X, sqrtm1);
	}

	if(!fe_isnonzero(h->X) && (s[31] >> 7) != 0)
		return -1;
	if(fe_isnegative(h->X) == (s[31] >> 7))
		fe_neg(h->X, h->X);

	fe_mul(h->T, h->X, h->Y);
	return 0;
}

static void
ge_p1p1_to_p2(ge_p2 *r, const ge_p1p1 *p)
{
	fe_mul(r->X, p->X, p->T);
	fe_mul(r->Y, p->Y, p->Z);
	fe_mul(r->Z, p->Z, p->T);
}

static void
ge_p1p1_to_p3(ge_p3 *r, const ge_p1p1 *p)
{
	fe_mul(r->X, p->X, p->T);
	fe_mul(r->Y, p->Y, p->Z);
	fe_mul(r->Z, p->Z, p->T);
	fe_mul(r->T, p->X, p->Y);
}

static void
ge_p2_dbl(ge_p1p1 *r, const ge_p2 *p)
{
	fe t0;

	fe_sq(r->X, p->X);
	fe_sq(r->Z, p->Y);
	fe_sq2(r->T, p->Z);
	fe_add(r->Y, p->X, p->Y);
	fe_sq(t0, r->Y);
	fe_add(r->Y, r->Z, r->X);
	fe_sub(r->Z, r->Z, r->X);
	fe_sub(r->X, t0, r->Y);
	fe_sub(r->T, r->T, r->Z);
}

static void
ge_p3_dbl(ge_p1p1 *r, const ge_p3 *p)
{
	ge_p2 q;
	fe_copy(q.X, p->X);
	fe_copy(q.Y, p->Y);
	fe_copy(q.Z, p->Z);
	ge_p2_dbl(r, &q);
}

static void
ge_madd(ge_p1p1 *r, const ge_p3 *p, const ge_precomp *q)
{
	fe t0;

	fe_add(r->X, p->Y, p->X);
	fe_sub(r->Y, p->Y, p->X);
	fe_mul(r->Z, r->X, q->yplusx);
	fe_mul(r->Y, r->Y, q->yminusx);
	fe_mul(r->T, q->xy2d, p->T);
	fe_add(t0, p->Z, p->Z);
	fe_sub(r->X, r->Z, r->Y);
	fe_add(r->Y, r->Z, r->Y);
	fe_add(r->Z, t0, r->T);
	fe_sub(r->T, t0, r->T);
}

static void
ge_msub(ge_p1p1 *r, const ge_p3 *p, const ge_precomp *q)
{
	fe t0;

	fe_add(r->X, p->Y, p->X);
	fe_sub(r->Y, p->Y, p->X);
	fe_mul(r->Z, r->X, q->yminusx);
	fe_mul(r->Y, r->Y, q->yplusx);
	fe_mul(r->T, q->xy2d, p->T);
	fe_add(t0, p->Z, p->Z);
	fe_sub(r->X, r->Z, r->Y);
	fe_add(r->Y, r->Z, r->Y);
	fe_sub(r->Z, t0, r->T);
	fe_add(r->T, t0, r->T);
}

static void
ge_add(ge_p1p1 *r, const ge_p3 *p, const ge_cached *q)
{
	fe t0;

	fe_add(r->X, p->Y, p->X);
	fe_sub(r->Y, p->Y, p->X);
	fe_mul(r->Z, r->X, q->YplusX);
	fe_mul(r->Y, r->Y, q->YminusX);
	fe_mul(r->T, q->T2d, p->T);
	fe_mul(t0, p->Z, q->Z);
	fe_add(t0, t0, t0);
	fe_sub(r->X, r->Z, r->Y);
	fe_add(r->Y, r->Z, r->Y);
	fe_add(r->Z, t0, r->T);
	fe_sub(r->T, t0, r->T);
}

static void
ge_sub(ge_p1p1 *r, const ge_p3 *p, const ge_cached *q)
{
	fe t0;

	fe_add(r->X, p->Y, p->X);
	fe_sub(r->Y, p->Y, p->X);
	fe_mul(r->Z, r->X, q->YminusX);
	fe_mul(r->Y, r->Y, q->YplusX);
	fe_mul(r->T, q->T2d, p->T);
	fe_mul(t0, p->Z, q->Z);
	fe_add(t0, t0, t0);
	fe_sub(r->X, r->Z, r->Y);
	fe_add(r->Y, r->Z, r->Y);
	fe_sub(r->Z, t0, r->T);
	fe_add(r->T, t0, r->T);
}

static void
ge_p3_to_cached(ge_cached *r, const ge_p3 *p)
{
	fe_add(r->YplusX, p->Y, p->X);
	fe_sub(r->YminusX, p->Y, p->X);
	fe_copy(r->Z, p->Z);
	fe_mul(r->T2d, p->T, d2);
}

/*
 * Base point B = (x, 4/5)
 * x = 15112221349535400772501151409588531511454012693041857206046113283949847762202
 * y = 46316835694926478169428394003475163141307993866256225615783033603165251855960
 * Note: Using non-negative limbs for compatibility with fe_reduce
 */
static const fe Bx = {
	52811034, 25909283, 16144682, 17082669, 27570973,
	30858332, 40966398, 8378388, 20764389, 8758491
};

static const fe By = {
	40265304, 26843545, 13421772, 20132659, 26843545,
	6710886, 53687091, 13421772, 40265318, 26843545
};

/*
 * r = t[n], n 0 to 7, in constant time: every entry is read and the
 * one wanted kept by a mask, so neither a branch nor an address is made
 * from n, which is three bits of a secret scalar.
 */
static void
ge_cached_select(ge_cached *r, const ge_cached *t, u32 n)
{
	i32 mask;
	u32 j;
	int i;

	memset(r, 0, sizeof(*r));
	for(j = 0; j < 8; j++){
		mask = -(i32)(((j ^ n) - 1) >> 31);	/* all ones when j is n */
		for(i = 0; i < 10; i++){
			r->YplusX[i] |= t[j].YplusX[i] & mask;
			r->YminusX[i] |= t[j].YminusX[i] & mask;
			r->Z[i] |= t[j].Z[i] & mask;
			r->T2d[i] |= t[j].T2d[i] & mask;
		}
	}
}

/* r = -r where mask is all ones: Y+X and Y-X change places, T its sign */
static void
ge_cached_negate(ge_cached *r, i32 mask)
{
	i32 x;
	int i;

	for(i = 0; i < 10; i++){
		x = (r->YplusX[i] ^ r->YminusX[i]) & mask;
		r->YplusX[i] ^= x;
		r->YminusX[i] ^= x;
		r->T2d[i] = (r->T2d[i] ^ mask) - mask;
	}
}

static void sc_reduce(uchar *s);

/*
 * h = [a]B, a any 256 bits, in constant time: a is the secret scalar
 * when a key is made and the nonce when a message is signed.
 *
 * This was double-and-add, the addition made only for the bits of a
 * that are set: the time said how many there are, and which additions
 * were made (a branch a neighbour's cache or branch predictor sees)
 * said which.  A nonce's bits are the key's (S = r + ha).
 *
 * Then a was taken four bits at a time and one of 0B, 1B, ... 15B added
 * always.  But 0B is 0s and 1s, and a Cortex-A53 multiplies by 0
 * faster: on a Raspberry Pi Zero 2 W the time followed how many of the
 * digits were 0.
 *
 * Now every digit is odd, from -15 to 15.  k is a mod L, with L (which
 * is odd) added if that is even; B's order is L, so [k]B is [a]B.  Being
 * odd, k is the sum of (2u[i] - 15) 16^i for i from 0 to 63, where the
 * u[i] are the four-bit digits of (k + 16^64 - 1)/2, which is k>>1 with
 * the top bit set.  h is doubled four times and one of B, 3B, ... 15B
 * added or taken away, always, chosen by ge_cached_select.  Only the
 * first of these is to the neutral element, whatever a is; that is a
 * sound use of ge_add: it is the unified addition of Hisil, Wong, Carter
 * and Dawson ("Twisted Edwards curves revisited", 2008), which on this
 * curve is complete, with no special case for equal or neutral points,
 * -1 being a square and d not (Bernstein and Lange, "Faster addition and
 * doubling on elliptic curves", 2007).  The table is public; it is made
 * here each time (a doubling and seven additions).
 */
static void
ge_scalarmult_base(ge_p3 *h, const uchar *a)
{
	static const uchar order[32] = {	/* L */
		0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58,
		0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
		0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10
	};
	ge_p3 B, B2;
	ge_p1p1 t;
	ge_p2 p2;
	ge_cached Bcached, sel, tab[8];
	uchar k[64];
	u32 c, u, even, neg;
	int i;
	static int tested = 0;

	/* Load base point B and cache it */
	fe_copy(B.X, Bx);
	fe_copy(B.Y, By);
	fe_1(B.Z);
	fe_mul(B.T, Bx, By);
	ge_p3_to_cached(&Bcached, &B);

	/* One-time self-test: verify curve arithmetic correctness */
	if(!tested){
		uchar one[32] = {1};
		uchar Benc[32], result[32];
		ge_p3 test;

		tested = 1;

		/* Verify [1]B = B */
		ge_p3_tobytes(Benc, &B);
		ge_p3_0(&test);
		for(i = 255; i >= 0; i--){
			ge_p3_dbl(&t, &test);
			ge_p1p1_to_p3(&test, &t);
			if((one[i/8] >> (i&7)) & 1){
				ge_add(&t, &test, &Bcached);
				ge_p1p1_to_p3(&test, &t);
			}
		}
		ge_p3_tobytes(result, &test);
		if(memcmp(Benc, result, 32) != 0)
			{ fprint(2, "ed25519: [1]B != B\n"); abort(); }

		/* Verify [2]B via scalar mult matches doubling */
		{
			uchar two[32] = {2};
			ge_p3 twoB_scalarmult, twoB_dbl;
			uchar enc1[32], enc2[32];

			ge_p3_0(&twoB_scalarmult);
			for(i = 255; i >= 0; i--){
				ge_p3_dbl(&t, &twoB_scalarmult);
				ge_p1p1_to_p3(&twoB_scalarmult, &t);
				if((two[i/8] >> (i&7)) & 1){
					ge_add(&t, &twoB_scalarmult, &Bcached);
					ge_p1p1_to_p3(&twoB_scalarmult, &t);
				}
			}
			ge_p3_dbl(&t, &B);
			ge_p1p1_to_p3(&twoB_dbl, &t);
			ge_p3_tobytes(enc1, &twoB_scalarmult);
			ge_p3_tobytes(enc2, &twoB_dbl);
			if(memcmp(enc1, enc2, 32) != 0)
				{ fprint(2, "ed25519: [2]B scalar mult != doubling\n"); abort(); }
		}

		/* RFC 8032 Test Vector 1: verify keypair and signature */
		{
			static const uchar rfc_seed[32] = {
				0x9d, 0x61, 0xb1, 0x9d, 0xef, 0xfd, 0x5a, 0x60,
				0xba, 0x84, 0x4a, 0xf4, 0x92, 0xec, 0x2c, 0xc4,
				0x44, 0x49, 0xc5, 0x69, 0x7b, 0x32, 0x69, 0x19,
				0x70, 0x3b, 0xac, 0x03, 0x1c, 0xae, 0x7f, 0x60
			};
			static const uchar rfc_pk[32] = {
				0xd7, 0x5a, 0x98, 0x01, 0x82, 0xb1, 0x0a, 0xb7,
				0xd5, 0x4b, 0xfe, 0xd3, 0xc9, 0x64, 0x07, 0x3a,
				0x0e, 0xe1, 0x72, 0xf3, 0xda, 0xa6, 0x23, 0x25,
				0xaf, 0x02, 0x1a, 0x68, 0xf7, 0x07, 0x51, 0x1a
			};
			static const uchar rfc_sig[64] = {
				0xe5, 0x56, 0x43, 0x00, 0xc3, 0x60, 0xac, 0x72,
				0x90, 0x86, 0xe2, 0xcc, 0x80, 0x6e, 0x82, 0x8a,
				0x84, 0x87, 0x7f, 0x1e, 0xb8, 0xe5, 0xd9, 0x74,
				0xd8, 0x73, 0xe0, 0x65, 0x22, 0x49, 0x01, 0x55,
				0x5f, 0xb8, 0x82, 0x15, 0x90, 0xa3, 0x3b, 0xac,
				0xc6, 0x1e, 0x39, 0x70, 0x1c, 0xf9, 0xb4, 0x6b,
				0xd2, 0x5b, 0xf5, 0xf0, 0x59, 0x5b, 0xbe, 0x24,
				0x65, 0x51, 0x41, 0x43, 0x8e, 0x7a, 0x10, 0x0b
			};
			uchar test_pk[32], test_sk[64], test_sig[64];
			uchar test_hash[64];
			ge_p3 test_A;

			/* Verify public key derivation */
			sha512((uchar*)rfc_seed, 32, test_hash, nil);
			test_hash[0] &= 248;
			test_hash[31] &= 127;
			test_hash[31] |= 64;
			ge_scalarmult_base(&test_A, test_hash);
			ge_p3_tobytes(test_pk, &test_A);
			if(memcmp(rfc_pk, test_pk, 32) != 0)
				{ fprint(2, "ed25519: RFC 8032 pk mismatch\n"); abort(); }

			/* Verify signature verification */
			if(!ed25519_verify(rfc_sig, nil, 0, rfc_pk))
				{ fprint(2, "ed25519: RFC 8032 verify failed\n"); abort(); }

			/* Verify signature generation */
			ed25519_create_keypair(test_pk, test_sk, rfc_seed);
			ed25519_sign(test_sig, nil, 0, test_sk);
			if(memcmp(test_sig, rfc_sig, 64) != 0)
				{ fprint(2, "ed25519: RFC 8032 sign mismatch\n"); abort(); }
		}
	}

	/* B, 3B, ..., 15B */
	ge_p3_dbl(&t, &B);
	ge_p1p1_to_p3(h, &t);
	ge_p3_to_cached(&sel, h);	/* 2B */
	tab[0] = Bcached;
	B2 = B;
	for(i = 1; i < 8; i++){
		ge_add(&t, &B2, &sel);
		ge_p1p1_to_p3(&B2, &t);
		ge_p3_to_cached(&tab[i], &B2);
	}

	/* k = a mod L, and L more if that is even; then k>>1 with the top bit set */
	memmove(k, a, 32);
	memset(k+32, 0, 32);
	sc_reduce(k);
	even = (u32)(k[0] & 1) - 1;
	c = 0;
	for(i = 0; i < 32; i++){
		c += k[i] + (order[i] & even);
		k[i] = c;
		c >>= 8;
	}
	for(i = 0; i < 31; i++)
		k[i] = k[i]>>1 | k[i+1]<<7;
	k[31] = k[31]>>1 | 0x80;

	ge_p3_0(h);
	for(i = 63; i >= 0; i--){
		/* h = 16h: only the last doubling needs T */
		ge_p3_dbl(&t, h);
		ge_p1p1_to_p2(&p2, &t);
		ge_p2_dbl(&t, &p2);
		ge_p1p1_to_p2(&p2, &t);
		ge_p2_dbl(&t, &p2);
		ge_p1p1_to_p2(&p2, &t);
		ge_p2_dbl(&t, &p2);
		ge_p1p1_to_p3(h, &t);

		/* the digit is 2u - 15: tab[u-8], or for u under 8 tab[7-u] taken away */
		u = (k[i/2] >> (4*(i&1))) & 15;
		neg = (u >> 3) - 1;
		ge_cached_select(&sel, tab, (u ^ neg) & 7);
		ge_cached_negate(&sel, (i32)neg);
		ge_add(&t, h, &sel);
		ge_p1p1_to_p3(h, &t);
	}
	/* k is a; the entry chosen last is four bits of it, and p2 a multiple by its top bits */
	secureZero(k, sizeof(k));
	secureZero(&sel, sizeof(sel));
	secureZero(&p2, sizeof(p2));
}

/*
 * Scalar reduction modulo L (group order)
 * L = 2^252 + 27742317777372353535851937790883648493
 */
static void
sc_reduce(uchar *s)
{
	i64 s0 = 2097151 & load_3(s);
	i64 s1 = 2097151 & (load_4(s + 2) >> 5);
	i64 s2 = 2097151 & (load_3(s + 5) >> 2);
	i64 s3 = 2097151 & (load_4(s + 7) >> 7);
	i64 s4 = 2097151 & (load_4(s + 10) >> 4);
	i64 s5 = 2097151 & (load_3(s + 13) >> 1);
	i64 s6 = 2097151 & (load_4(s + 15) >> 6);
	i64 s7 = 2097151 & (load_3(s + 18) >> 3);
	i64 s8 = 2097151 & load_3(s + 21);
	i64 s9 = 2097151 & (load_4(s + 23) >> 5);
	i64 s10 = 2097151 & (load_3(s + 26) >> 2);
	i64 s11 = 2097151 & (load_4(s + 28) >> 7);
	i64 s12 = 2097151 & (load_4(s + 31) >> 4);
	i64 s13 = 2097151 & (load_3(s + 34) >> 1);
	i64 s14 = 2097151 & (load_4(s + 36) >> 6);
	i64 s15 = 2097151 & (load_3(s + 39) >> 3);
	i64 s16 = 2097151 & load_3(s + 42);
	i64 s17 = 2097151 & (load_4(s + 44) >> 5);
	i64 s18 = 2097151 & (load_3(s + 47) >> 2);
	i64 s19 = 2097151 & (load_4(s + 49) >> 7);
	i64 s20 = 2097151 & (load_4(s + 52) >> 4);
	i64 s21 = 2097151 & (load_3(s + 55) >> 1);
	i64 s22 = 2097151 & (load_4(s + 57) >> 6);
	i64 s23 = (load_4(s + 60) >> 3);
	i64 carry0, carry1, carry2, carry3, carry4, carry5, carry6, carry7;
	i64 carry8, carry9, carry10, carry11, carry12, carry13, carry14, carry15;
	i64 carry16;

	s11 += s23 * 666643;
	s12 += s23 * 470296;
	s13 += s23 * 654183;
	s14 -= s23 * 997805;
	s15 += s23 * 136657;
	s16 -= s23 * 683901;
	s23 = 0;

	s10 += s22 * 666643;
	s11 += s22 * 470296;
	s12 += s22 * 654183;
	s13 -= s22 * 997805;
	s14 += s22 * 136657;
	s15 -= s22 * 683901;
	s22 = 0;

	s9 += s21 * 666643;
	s10 += s21 * 470296;
	s11 += s21 * 654183;
	s12 -= s21 * 997805;
	s13 += s21 * 136657;
	s14 -= s21 * 683901;
	s21 = 0;

	s8 += s20 * 666643;
	s9 += s20 * 470296;
	s10 += s20 * 654183;
	s11 -= s20 * 997805;
	s12 += s20 * 136657;
	s13 -= s20 * 683901;
	s20 = 0;

	s7 += s19 * 666643;
	s8 += s19 * 470296;
	s9 += s19 * 654183;
	s10 -= s19 * 997805;
	s11 += s19 * 136657;
	s12 -= s19 * 683901;
	s19 = 0;

	s6 += s18 * 666643;
	s7 += s18 * 470296;
	s8 += s18 * 654183;
	s9 -= s18 * 997805;
	s10 += s18 * 136657;
	s11 -= s18 * 683901;
	s18 = 0;

	carry6 = (s6 + (1 << 20)) >> 21; s7 += carry6; s6 -= SHL(carry6, 21);
	carry8 = (s8 + (1 << 20)) >> 21; s9 += carry8; s8 -= SHL(carry8, 21);
	carry10 = (s10 + (1 << 20)) >> 21; s11 += carry10; s10 -= SHL(carry10, 21);
	carry12 = (s12 + (1 << 20)) >> 21; s13 += carry12; s12 -= SHL(carry12, 21);
	carry14 = (s14 + (1 << 20)) >> 21; s15 += carry14; s14 -= SHL(carry14, 21);
	carry16 = (s16 + (1 << 20)) >> 21; s17 += carry16; s16 -= SHL(carry16, 21);

	carry7 = (s7 + (1 << 20)) >> 21; s8 += carry7; s7 -= SHL(carry7, 21);
	carry9 = (s9 + (1 << 20)) >> 21; s10 += carry9; s9 -= SHL(carry9, 21);
	carry11 = (s11 + (1 << 20)) >> 21; s12 += carry11; s11 -= SHL(carry11, 21);
	carry13 = (s13 + (1 << 20)) >> 21; s14 += carry13; s13 -= SHL(carry13, 21);
	carry15 = (s15 + (1 << 20)) >> 21; s16 += carry15; s15 -= SHL(carry15, 21);

	s5 += s17 * 666643;
	s6 += s17 * 470296;
	s7 += s17 * 654183;
	s8 -= s17 * 997805;
	s9 += s17 * 136657;
	s10 -= s17 * 683901;
	s17 = 0;

	s4 += s16 * 666643;
	s5 += s16 * 470296;
	s6 += s16 * 654183;
	s7 -= s16 * 997805;
	s8 += s16 * 136657;
	s9 -= s16 * 683901;
	s16 = 0;

	s3 += s15 * 666643;
	s4 += s15 * 470296;
	s5 += s15 * 654183;
	s6 -= s15 * 997805;
	s7 += s15 * 136657;
	s8 -= s15 * 683901;
	s15 = 0;

	s2 += s14 * 666643;
	s3 += s14 * 470296;
	s4 += s14 * 654183;
	s5 -= s14 * 997805;
	s6 += s14 * 136657;
	s7 -= s14 * 683901;
	s14 = 0;

	s1 += s13 * 666643;
	s2 += s13 * 470296;
	s3 += s13 * 654183;
	s4 -= s13 * 997805;
	s5 += s13 * 136657;
	s6 -= s13 * 683901;
	s13 = 0;

	s0 += s12 * 666643;
	s1 += s12 * 470296;
	s2 += s12 * 654183;
	s3 -= s12 * 997805;
	s4 += s12 * 136657;
	s5 -= s12 * 683901;
	s12 = 0;

	carry0 = (s0 + (1 << 20)) >> 21; s1 += carry0; s0 -= SHL(carry0, 21);
	carry2 = (s2 + (1 << 20)) >> 21; s3 += carry2; s2 -= SHL(carry2, 21);
	carry4 = (s4 + (1 << 20)) >> 21; s5 += carry4; s4 -= SHL(carry4, 21);
	carry6 = (s6 + (1 << 20)) >> 21; s7 += carry6; s6 -= SHL(carry6, 21);
	carry8 = (s8 + (1 << 20)) >> 21; s9 += carry8; s8 -= SHL(carry8, 21);
	carry10 = (s10 + (1 << 20)) >> 21; s11 += carry10; s10 -= SHL(carry10, 21);

	carry1 = (s1 + (1 << 20)) >> 21; s2 += carry1; s1 -= SHL(carry1, 21);
	carry3 = (s3 + (1 << 20)) >> 21; s4 += carry3; s3 -= SHL(carry3, 21);
	carry5 = (s5 + (1 << 20)) >> 21; s6 += carry5; s5 -= SHL(carry5, 21);
	carry7 = (s7 + (1 << 20)) >> 21; s8 += carry7; s7 -= SHL(carry7, 21);
	carry9 = (s9 + (1 << 20)) >> 21; s10 += carry9; s9 -= SHL(carry9, 21);
	carry11 = (s11 + (1 << 20)) >> 21; s12 += carry11; s11 -= SHL(carry11, 21);

	s0 += s12 * 666643;
	s1 += s12 * 470296;
	s2 += s12 * 654183;
	s3 -= s12 * 997805;
	s4 += s12 * 136657;
	s5 -= s12 * 683901;
	s12 = 0;

	carry0 = s0 >> 21; s1 += carry0; s0 -= SHL(carry0, 21);
	carry1 = s1 >> 21; s2 += carry1; s1 -= SHL(carry1, 21);
	carry2 = s2 >> 21; s3 += carry2; s2 -= SHL(carry2, 21);
	carry3 = s3 >> 21; s4 += carry3; s3 -= SHL(carry3, 21);
	carry4 = s4 >> 21; s5 += carry4; s4 -= SHL(carry4, 21);
	carry5 = s5 >> 21; s6 += carry5; s5 -= SHL(carry5, 21);
	carry6 = s6 >> 21; s7 += carry6; s6 -= SHL(carry6, 21);
	carry7 = s7 >> 21; s8 += carry7; s7 -= SHL(carry7, 21);
	carry8 = s8 >> 21; s9 += carry8; s8 -= SHL(carry8, 21);
	carry9 = s9 >> 21; s10 += carry9; s9 -= SHL(carry9, 21);
	carry10 = s10 >> 21; s11 += carry10; s10 -= SHL(carry10, 21);
	carry11 = s11 >> 21; s12 += carry11; s11 -= SHL(carry11, 21);

	s0 += s12 * 666643;
	s1 += s12 * 470296;
	s2 += s12 * 654183;
	s3 -= s12 * 997805;
	s4 += s12 * 136657;
	s5 -= s12 * 683901;
	s12 = 0;

	carry0 = s0 >> 21; s1 += carry0; s0 -= SHL(carry0, 21);
	carry1 = s1 >> 21; s2 += carry1; s1 -= SHL(carry1, 21);
	carry2 = s2 >> 21; s3 += carry2; s2 -= SHL(carry2, 21);
	carry3 = s3 >> 21; s4 += carry3; s3 -= SHL(carry3, 21);
	carry4 = s4 >> 21; s5 += carry4; s4 -= SHL(carry4, 21);
	carry5 = s5 >> 21; s6 += carry5; s5 -= SHL(carry5, 21);
	carry6 = s6 >> 21; s7 += carry6; s6 -= SHL(carry6, 21);
	carry7 = s7 >> 21; s8 += carry7; s7 -= SHL(carry7, 21);
	carry8 = s8 >> 21; s9 += carry8; s8 -= SHL(carry8, 21);
	carry9 = s9 >> 21; s10 += carry9; s9 -= SHL(carry9, 21);
	carry10 = s10 >> 21; s11 += carry10; s10 -= SHL(carry10, 21);

	s[0] = (uchar)(s0);
	s[1] = (uchar)(s0 >> 8);
	s[2] = (uchar)((s0 >> 16) | (s1 << 5));
	s[3] = (uchar)(s1 >> 3);
	s[4] = (uchar)(s1 >> 11);
	s[5] = (uchar)((s1 >> 19) | (s2 << 2));
	s[6] = (uchar)(s2 >> 6);
	s[7] = (uchar)((s2 >> 14) | (s3 << 7));
	s[8] = (uchar)(s3 >> 1);
	s[9] = (uchar)(s3 >> 9);
	s[10] = (uchar)((s3 >> 17) | (s4 << 4));
	s[11] = (uchar)(s4 >> 4);
	s[12] = (uchar)(s4 >> 12);
	s[13] = (uchar)((s4 >> 20) | (s5 << 1));
	s[14] = (uchar)(s5 >> 7);
	s[15] = (uchar)((s5 >> 15) | (s6 << 6));
	s[16] = (uchar)(s6 >> 2);
	s[17] = (uchar)(s6 >> 10);
	s[18] = (uchar)((s6 >> 18) | (s7 << 3));
	s[19] = (uchar)(s7 >> 5);
	s[20] = (uchar)(s7 >> 13);
	s[21] = (uchar)(s8);
	s[22] = (uchar)(s8 >> 8);
	s[23] = (uchar)((s8 >> 16) | (s9 << 5));
	s[24] = (uchar)(s9 >> 3);
	s[25] = (uchar)(s9 >> 11);
	s[26] = (uchar)((s9 >> 19) | (s10 << 2));
	s[27] = (uchar)(s10 >> 6);
	s[28] = (uchar)((s10 >> 14) | (s11 << 7));
	s[29] = (uchar)(s11 >> 1);
	s[30] = (uchar)(s11 >> 9);
	s[31] = (uchar)(s11 >> 17);
}

/*
 * s = (a*b + c) mod L, each 32 bytes, little-endian, in constant time:
 * in a signature S = (h*a + r) mod L, a is the secret scalar and r the
 * nonce, and either gives the other away (RFC 8032 5.1.6).
 *
 * It was libmp's mpmul, mpadd and mpmod, which loop by the operands'
 * significant digits, divide by trial quotients and corrections that
 * depend on the values, and allocate.
 *
 * Now the product and sum are made whole, 512 bits in sixteen 32-bit
 * limbs by the schoolbook method (a 32 by 32 bit multiplication into
 * 64 bits, the same steps whatever the values), and reduced by
 * sc_reduce, ref10's reduction of a 512-bit number mod L in fixed
 * limbs, which the nonce and h already go through.  Any a, b and c
 * fit: (2^256-1)^2 + 2^256-1 is less than 2^512.
 */
static void
sc_muladd(uchar *s, const uchar *a, const uchar *b, const uchar *c)
{
	u32 al[8], bl[8], p[16];
	uchar w[64];
	u64 t;
	int i, j;

	for(i = 0; i < 8; i++){
		al[i] = (u32)load_4(a + 4*i);
		bl[i] = (u32)load_4(b + 4*i);
		p[i] = (u32)load_4(c + 4*i);
		p[i+8] = 0;
	}
	for(i = 0; i < 8; i++){
		/* t is at most (2^32-1)^2 + 2(2^32-1) = 2^64-1 */
		t = 0;
		for(j = 0; j < 8; j++){
			t += (u64)al[i]*bl[j] + p[i+j];
			p[i+j] = (u32)t;
			t >>= 32;
		}
		p[i+8] = (u32)t;
	}
	for(i = 0; i < 16; i++){
		w[4*i] = (uchar)p[i];
		w[4*i+1] = (uchar)(p[i] >> 8);
		w[4*i+2] = (uchar)(p[i] >> 16);
		w[4*i+3] = (uchar)(p[i] >> 24);
	}
	sc_reduce(w);
	memmove(s, w, 32);
	secureZero(al, sizeof(al));
	secureZero(bl, sizeof(bl));
	secureZero(p, sizeof(p));
	secureZero(w, sizeof(w));
	secureZero(&t, sizeof(t));
}

/*
 * Ed25519 core operations
 */
/*
 * Is the scalar s (little-endian) less than the group's order L?  RFC
 * 8032 5.1.7 has a verifier refuse a signature whose S is not: [L]B is
 * the identity, so S+L, S+2L, ... gave the same point as S and every
 * signature verified in several encodings.  Not secret: a signature's.
 */
static int
sc_lt_L(const uchar *s)
{
	static const uchar L_le[32] = {
		0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58,
		0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
		0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10
	};
	int i;

	for(i = 31; i >= 0; i--){
		if(s[i] < L_le[i])
			return 1;
		if(s[i] > L_le[i])
			return 0;
	}
	return 0;	/* L itself */
}

static void
keypair_work(uchar *pk, uchar *sk, const uchar *seed)
{
	ge_p3 A;
	uchar hash[SHA512dlen];
	DigestState st;

	/* Hash seed to create secret scalar */
	memset(&st, 0, sizeof(st));
	sha512((uchar*)seed, Ed25519SeedLen, hash, &st);
	hash[0] &= 248;
	hash[31] &= 127;
	hash[31] |= 64;

	/* Compute public key A = [s]B */
	ge_scalarmult_base(&A, hash);
	ge_p3_tobytes(pk, &A);

	/* Secret key is seed || public key */
	memmove(sk, seed, Ed25519SeedLen);
	memmove(sk + Ed25519SeedLen, pk, Ed25519PublicKeyLen);
	secureZero(hash, sizeof(hash));
	secureZero(&st, sizeof(st));
}

/*
 * The field and scalar arithmetic leaves products and reductions made
 * from the scalar and the nonce in its frames.  The functions that work
 * on a key call their workers through volatile pointers, so that each
 * has a frame of its own, and clear where it ran (secureStackClear,
 * libsec/securezero.c; tests/host/ct_leak_test.sh).
 */
enum { Edstack = 6144 };

static void
ed25519_create_keypair(uchar *pk, uchar *sk, const uchar *seed)
{
	DITON;
	void (*volatile f)(uchar*, uchar*, const uchar*) = keypair_work;

	f(pk, sk, seed);
	secureStackClear(Edstack);
}

static void	sign_work(uchar*, const uchar*, ulong, const uchar*);

static void
ed25519_sign(uchar *sig, const uchar *m, ulong mlen, const uchar *sk)
{
	DITON;
	void (*volatile f)(uchar*, const uchar*, ulong, const uchar*) = sign_work;

	f(sig, m, mlen, sk);
	secureStackClear(Edstack);
}

static void
sign_work(uchar *sig, const uchar *m, ulong mlen, const uchar *sk)
{
	uchar hash[SHA512dlen];
	uchar hram[SHA512dlen];
	uchar r[SHA512dlen];
	ge_p3 R;
	DigestState *ds, st;

	/* Hash secret key half to get prefix for nonce derivation */
	memset(&st, 0, sizeof(st));
	sha512((uchar*)sk, Ed25519SeedLen, hash, &st);
	hash[0] &= 248;
	hash[31] &= 127;
	hash[31] |= 64;

	/*
	 * Compute nonce r = H(prefix || m).  The digest's state is on
	 * this stack: given nil, sha512 allocates one, and gives nil back
	 * when it cannot; the next call, given that nil, began a fresh
	 * digest, so the nonce was H(m) with no secret in it, and two
	 * signatures gave the key away.
	 */
	memset(&st, 0, sizeof(st));
	ds = sha512(hash + 32, 32, nil, &st);
	sha512((uchar*)m, mlen, r, ds);
	sc_reduce(r);

	/* Compute R = [r]B */
	ge_scalarmult_base(&R, r);
	ge_p3_tobytes(sig, &R);

	/* Compute S = r + H(R || A || m) * s */
	memset(&st, 0, sizeof(st));
	ds = sha512(sig, 32, nil, &st);
	ds = sha512((uchar*)sk + 32, 32, nil, ds);
	sha512((uchar*)m, mlen, hram, ds);
	sc_reduce(hram);

	/* s * hram + r mod L -> sig[32..63] */
	sc_muladd(sig + 32, hram, hash, r);

	secureZero(hash, sizeof(hash));
	secureZero(r, sizeof(r));
	secureZero(&st, sizeof(st));
}

static int
ed25519_verify(const uchar *sig, const uchar *m, ulong mlen, const uchar *pk)
{
	ge_p3 A;
	uchar h[SHA512dlen];
	uchar Rcheck[32];
	ge_p3 R;
	ge_p1p1 t;
	ge_p2 Rp2;
	ge_cached Acached;
	DigestState *ds, st;
	int i;

	if(!sc_lt_L(sig + 32))
		return 0;

	/* Decode public key */
	if(ge_frombytes_negate_vartime(&A, pk) != 0)
		return 0;

	/* h = H(R || A || m); the state is ours, as in ed25519_sign */
	memset(&st, 0, sizeof(st));
	ds = sha512((uchar*)sig, 32, nil, &st);
	ds = sha512((uchar*)pk, 32, nil, ds);
	sha512((uchar*)m, mlen, h, ds);
	sc_reduce(h);

	/* Compute R' = [S]B - [h]A */
	ge_p3_to_cached(&Acached, &A);

	/* [h](-A) via double-and-add (A is already negated) */
	ge_p3_0(&R);
	for(i = 255; i >= 0; i--){
		ge_p3_dbl(&t, &R);
		ge_p1p1_to_p3(&R, &t);
		if((h[i/8] >> (i&7)) & 1){
			ge_add(&t, &R, &Acached);
			ge_p1p1_to_p3(&R, &t);
		}
	}

	/* [S]B + [h](-A) = R' */
	{
		ge_p3 SB;
		ge_cached SBcached;

		ge_scalarmult_base(&SB, sig + 32);
		ge_p3_to_cached(&SBcached, &SB);
		ge_add(&t, &R, &SBcached);
		ge_p1p1_to_p2(&Rp2, &t);
	}

	/* Convert to bytes and compare with sig[0..31] */
	{
		fe recip, x, y;
		fe_invert(recip, Rp2.Z);
		fe_mul(x, Rp2.X, recip);
		fe_mul(y, Rp2.Y, recip);
		fe_tobytes(Rcheck, y);
		Rcheck[31] ^= fe_isnegative(x) << 7;
	}

	/* Constant time comparison */
	{
		uchar diff = 0;
		for(i = 0; i < 32; i++)
			diff |= sig[i] ^ Rcheck[i];
		return diff == 0;
	}
}
