#include "os.h"
#include <libsec.h>
#include <dit.h>

/*
 * AES-GCM (Galois/Counter Mode) per NIST SP 800-38D.
 *
 * GHASH, multiplication by H = AES_K(0^128) in GF(2^128), is by PMULL
 * or PCLMULQDQ where the processor has it (ghasharm64.c, ghashamd64.c)
 * and otherwise by the C below,
 * which takes the same time whatever the data and the key: it looks up no
 * table.  The 4-bit table it replaces (Shoup's) was indexed by nibbles of
 * the running hash, which a cache shared with an attacker shows.  The
 * counter mode is aes.c's aesCTR32: four counters at a time through its
 * bit planes, or aesarm64.c's and aesamd64.c's where AES has its
 * instructions.
 */

/* ghasharm64.c: the ARMv8 instructions, where the processor has them */
int	ghasharm64ok(void);
void	ghasharm64(uchar y[16], const uchar h[16], const uchar *p, ulong n);

/* ghashamd64.c: x86-64's, where cpuid says the processor has them */
int	ghashamd64ok(void);
void	ghashamd64(uchar y[16], const uchar h[16], const uchar *p, ulong n);

static u64int
be64(const uchar *b)
{
	return (u64int)b[0]<<56 | (u64int)b[1]<<48 | (u64int)b[2]<<40 | (u64int)b[3]<<32
	     | (u64int)b[4]<<24 | (u64int)b[5]<<16 | (u64int)b[6]<<8 | (u64int)b[7];
}

static void
put64(uchar *b, u64int v)
{
	b[0] = v>>56; b[1] = v>>48; b[2] = v>>40; b[3] = v>>32;
	b[4] = v>>24; b[5] = v>>16; b[6] = v>>8;  b[7] = v;
}

/*
 * Constant-time GHASH by integer multiplication, after BearSSL's
 * ghash_ctmul64 (Copyright (c) 2016 Thomas Pornin; MIT licence: "Permission
 * is hereby granted, free of charge, to any person obtaining a copy of this
 * software ... The above copyright notice and this permission notice shall
 * be included in all copies or substantial portions of the Software.").
 *
 * bmul64 is a carry-less 64x64 multiply, low 64 bits: each operand is
 * split into four interleaved bit sets (every fourth bit), so the carries
 * of the ordinary multiplications land in bits that are masked away.  The
 * high halves come from the same multiply of the bit-reversed operands.
 *
 * A Cortex-A53 multiplies a cycle faster when the upper half of either
 * number is 0, and one bit in four is often that: 1 number in 256.  So
 * each set is moved down to bits 0, 4, 8 ... and has bit 63 set too, which
 * adds only to bit 63 of a product: masked away in the first, and moved
 * out by the shift that puts each of the others back in its place.
 * The compiler could work that out and leave the bit unset, so it is
 * hidden from it.
 */
static u64int
mulbits(u64int x)
{
	x = (x & 0x1111111111111111ULL) | 0x8000000000000000ULL;
#if defined(__GNUC__) || defined(__clang__)
	__asm__("" : "+r"(x));
#endif
	return x;
}

#ifndef MUL64	/* the test counts what is multiplied */
#define MUL64(a, b)	((a) * (b))
#endif

static u64int
bmul64(u64int x, u64int y)
{
	u64int x0, x1, x2, x3, y0, y1, y2, y3, z0, z1, z2, z3;

	x0 = mulbits(x);
	x1 = mulbits(x >> 1);
	x2 = mulbits(x >> 2);
	x3 = mulbits(x >> 3);
	y0 = mulbits(y);
	y1 = mulbits(y >> 1);
	y2 = mulbits(y >> 2);
	y3 = mulbits(y >> 3);
	z0 = MUL64(x0, y0) ^ ((MUL64(x1, y3) ^ MUL64(x2, y2) ^ MUL64(x3, y1)) << 4);
	z1 = ((MUL64(x0, y1) ^ MUL64(x1, y0)) << 1) ^ ((MUL64(x2, y3) ^ MUL64(x3, y2)) << 5);
	z2 = ((MUL64(x0, y2) ^ MUL64(x1, y1) ^ MUL64(x2, y0)) << 2) ^ (MUL64(x3, y3) << 6);
	z3 = (MUL64(x0, y3) ^ MUL64(x1, y2) ^ MUL64(x2, y1) ^ MUL64(x3, y0)) << 3;
	z0 &= 0x1111111111111111ULL;
	z1 &= 0x2222222222222222ULL;
	z2 &= 0x4444444444444444ULL;
	z3 &= 0x8888888888888888ULL;
	return z0 | z1 | z2 | z3;
}

static u64int
rev64(u64int x)
{
#define RMS(m, s) x = ((x & (u64int)(m)) << (s)) | ((x >> (s)) & (u64int)(m))
	RMS(0x5555555555555555ULL, 1);
	RMS(0x3333333333333333ULL, 2);
	RMS(0x0F0F0F0F0F0F0F0FULL, 4);
	RMS(0x00FF00FF00FF00FFULL, 8);
	RMS(0x0000FFFF0000FFFFULL, 16);
#undef RMS
	return (x << 32) | (x >> 32);
}

/* Y = (Y ^ X) * H for each 16-byte X of p; n a multiple of 16 */
static void
ghashct(uchar y[16], const uchar h[16], const uchar *p, ulong n)
{
	u64int y0, y1, h0, h1, h2, h0r, h1r, h2r;
	u64int y0r, y1r, y2, y2r, z0, z1, z2, z0h, z1h, z2h, v0, v1, v2, v3;

	y1 = be64(y);
	y0 = be64(y + 8);
	h1 = be64(h);
	h0 = be64(h + 8);
	h0r = rev64(h0);
	h1r = rev64(h1);
	h2 = h0 ^ h1;
	h2r = h0r ^ h1r;
	for(; n >= 16; n -= 16, p += 16){
		y1 ^= be64(p);
		y0 ^= be64(p + 8);
		y0r = rev64(y0);
		y1r = rev64(y1);
		y2 = y0 ^ y1;
		y2r = y0r ^ y1r;

		/* Karatsuba: low halves, and the high halves bit-reversed */
		z0 = bmul64(y0, h0);
		z1 = bmul64(y1, h1);
		z2 = bmul64(y2, h2);
		z0h = bmul64(y0r, h0r);
		z1h = bmul64(y1r, h1r);
		z2h = bmul64(y2r, h2r);
		z2 ^= z0 ^ z1;
		z2h ^= z0h ^ z1h;
		z0h = rev64(z0h) >> 1;
		z1h = rev64(z1h) >> 1;
		z2h = rev64(z2h) >> 1;

		/* the 256-bit product, shifted one place (GHASH's bits are reflected) */
		v0 = z0;
		v1 = z0h ^ z2;
		v2 = z1 ^ z2h;
		v3 = z1h;
		v3 = (v3 << 1) | (v2 >> 63);
		v2 = (v2 << 1) | (v1 >> 63);
		v1 = (v1 << 1) | (v0 >> 63);
		v0 = (v0 << 1);

		/* reduced by x^128 + x^7 + x^2 + x + 1 */
		v2 ^= v0 ^ (v0 >> 1) ^ (v0 >> 2) ^ (v0 >> 7);
		v1 ^= (v0 << 63) ^ (v0 << 62) ^ (v0 << 57);
		v3 ^= v1 ^ (v1 >> 1) ^ (v1 >> 2) ^ (v1 >> 7);
		v2 ^= (v1 << 63) ^ (v1 << 62) ^ (v1 << 57);
		y0 = v2;
		y1 = v3;
	}
	put64(y, y1);
	put64(y + 8, y0);
}

/* the test's switch: nonzero forces the C (ghasharm64use and ghashamd64use are their own) */
static int ghashc;

void
aesgcmuseC(int on)
{
	ghashc = on;
}

/* whole blocks, by the instructions where there are any */
static void
ghash(uchar y[16], const uchar h[16], const uchar *p, ulong n)
{
	if(!ghashc && ghasharm64ok())
		ghasharm64(y, h, p, n);
	else if(!ghashc && ghashamd64ok())
		ghashamd64(y, h, p, n);
	else
		ghashct(y, h, p, n);
}

/* GHASH over data, with zero-padding to a block's end */
static void
ghash_update(AESGCMstate *s, uchar y[16], uchar *data, ulong len)
{
	uchar block[16];
	ulong whole;

	whole = len & ~(ulong)15;
	if(whole > 0)
		ghash(y, s->hkey, data, whole);
	if(len > whole){
		memset(block, 0, 16);
		memmove(block, data + whole, len - whole);
		ghash(y, s->hkey, block, 16);
		secureZero(block, sizeof(block));
	}
}

/* the length block: [len(AAD) in bits || len(C) in bits] */
static void
ghash_lengths(AESGCMstate *s, uchar y[16], ulong naad, ulong ndat)
{
	uchar lenblock[16];

	put64(lenblock, (u64int)naad*8);
	put64(lenblock+8, (u64int)ndat*8);
	ghash_update(s, y, lenblock, 16);
}

/* increment the rightmost 32 bits of J (counter) */
static void
gcm_inc32(uchar J[16])
{
	int i;
	for(i = 15; i >= 12; i--)
		if(++J[i] != 0)
			break;
}

/*
 * dat ^= AES_K(J0+1), AES_K(J0+2), ...: counter mode from J0's
 * successor.  aesCTR32 takes four counters at a time (and the
 * instructions' code where the processor has it).
 */
static void
gcm_ctr(AESGCMstate *s, uchar *dat, ulong ndat)
{
	uchar J[AESbsize];

	memmove(J, s->J0, AESbsize);
	gcm_inc32(J);
	aesCTR32(&s->a, J, dat, ndat);
	secureZero(J, sizeof(J));
}

/* a state setupAESGCMstate made of a key and an IV that are ones */
static int
gcmok(AESGCMstate *s)
{
	return s->a.setup == AESset && (s->a.rounds == 10 || s->a.rounds == 12 || s->a.rounds == 14);
}

void
setupAESGCMstate(AESGCMstate *s, uchar *key, int keylen, uchar *iv, int ivlen)
{
	DITON;
	uchar zero[AESbsize];

	memset(s, 0, sizeof(*s));
	/*
	 * SP 800-38D 5.2.1.1: an IV has at least one bit.  With none J0
	 * was the block of zeros and the tag of an empty message was H.
	 * And a key that is one: see setupAESstate.  The state is left
	 * unset, and aesgcm_encrypt and aesgcm_decrypt refuse it.
	 */
	if(ivlen <= 0)
		return;
	setupAESstate(&s->a, key, keylen, nil);
	if(!gcmok(s)){
		memset(s, 0, sizeof(*s));
		return;
	}

	/* H = AES_K(0^128) */
	memset(zero, 0, AESbsize);
	aesEncryptBlock(&s->a, zero, s->hkey);

	/* compute J0 (initial counter) */
	if(ivlen == 12){
		/* common case: J0 = IV || 0^31 || 1 */
		memmove(s->J0, iv, 12);
		s->J0[12] = 0;
		s->J0[13] = 0;
		s->J0[14] = 0;
		s->J0[15] = 1;
	} else {
		/* general case: J0 = GHASH_H(IV || pad || len64) */
		memset(s->J0, 0, AESbsize);
		ghash_update(s, s->J0, iv, ivlen);
		ghash_lengths(s, s->J0, 0, ivlen);
	}
}

/*
 * Maximum plaintext/ciphertext length for AES-GCM per NIST SP 800-38D:
 * 2^32 - 2 blocks = (2^36 - 32) bytes.
 * Beyond this the 32-bit counter wraps, causing keystream reuse.
 */
#define AESGCM_MAXLEN	(((u64int)1 << 36) - 32)

/* the tag: GHASH(A, C) ^ AES_K(J0) */
static void
gcm_tag(AESGCMstate *s, uchar *aad, ulong naad, uchar *dat, ulong ndat, uchar tag[16])
{
	uchar y[16], block[AESbsize];
	int i;

	memset(y, 0, 16);
	ghash_update(s, y, aad, naad);
	ghash_update(s, y, dat, ndat);
	ghash_lengths(s, y, naad, ndat);
	aesEncryptBlock(&s->a, s->J0, block);
	for(i = 0; i < 16; i++)
		tag[i] = y[i] ^ block[i];
	secureZero(y, sizeof(y));
	secureZero(block, sizeof(block));
}

/*
 * AES-GCM encrypt.
 * dat is plaintext on input, ciphertext on output.
 * tag receives the 16-byte authentication tag.
 * Returns 0 on success, -1 if input exceeds GCM limits or the state
 * was made of no key (and then dat and the tag are zeros: a caller that
 * does not look sends neither the text nor a cipher of it).
 */
static int
encrypt_work(uchar *dat, ulong ndat, uchar *aad, ulong naad,
	uchar tag[16], AESGCMstate *s)
{
	if((u64int)ndat > AESGCM_MAXLEN)
		return -1;
	if(!gcmok(s)){
		memset(dat, 0, ndat);
		memset(tag, 0, 16);
		return -1;
	}
	gcm_ctr(s, dat, ndat);
	gcm_tag(s, aad, naad, dat, ndat, tag);
	return 0;
}

/*
 * AES-GCM decrypt.
 * dat is ciphertext on input, plaintext on output.
 * tag is the 16-byte authentication tag to verify.
 * Returns 0 on success, -1 on authentication failure or input overflow;
 * on failure dat is left as it was.
 */
static int
decrypt_work(uchar *dat, ulong ndat, uchar *aad, ulong naad,
	uchar tag[16], AESGCMstate *s)
{
	uchar computed[16];
	int i, diff;

	if((u64int)ndat > AESGCM_MAXLEN || !gcmok(s))
		return -1;
	gcm_tag(s, aad, naad, dat, ndat, computed);

	/* constant-time comparison */
	diff = 0;
	for(i = 0; i < 16; i++)
		diff |= computed[i] ^ tag[i];
	secureZero(computed, sizeof(computed));
	if(diff != 0)
		return -1;

	gcm_ctr(s, dat, ndat);
	return 0;
}

/*
 * The work is done in a frame of its own and the stack below is cleared
 * after it: the block cipher and GHASH leave words made from the key and
 * the plaintext in theirs (see secureStackClear).
 */
enum { Gcmstack = 3072 };

int
aesgcm_encrypt(uchar *dat, ulong ndat, uchar *aad, ulong naad,
	uchar tag[16], AESGCMstate *s)
{
	DITON;
	int (*volatile f)(uchar*, ulong, uchar*, ulong, uchar*, AESGCMstate*) = encrypt_work;
	int rv;

	rv = f(dat, ndat, aad, naad, tag, s);
	secureStackClear(Gcmstack);
	return rv;
}

int
aesgcm_decrypt(uchar *dat, ulong ndat, uchar *aad, ulong naad,
	uchar tag[16], AESGCMstate *s)
{
	DITON;
	int (*volatile f)(uchar*, ulong, uchar*, ulong, uchar*, AESGCMstate*) = decrypt_work;
	int rv;

	rv = f(dat, ndat, aad, naad, tag, s);
	secureStackClear(Gcmstack);
	return rv;
}
