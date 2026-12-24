/*
 * XTS-AES-256 (NIST SP 800-38E, which approves IEEE Std 1619-2007's
 * XTS-AES): the mode for storage, where a sector's ciphertext must be
 * as long as the sector and each sector is read and written by itself.
 *
 * A key is two AES-256 keys, Key1 for the data and Key2 for the tweak.
 * A data unit (a sector) has a number.  That number, as 16 bytes, least
 * significant first, is encrypted under Key2 to give T; block j of the
 * unit is then
 *
 *	C = E(Key1, P xor T) xor T,	T = T * x for the next block,
 *
 * the multiplication in GF(2^128) by the polynomial x^128+x^7+x^2+x+1,
 * the 16 bytes read as a number, least significant first.
 *
 * What is refused, and why:
 *   - a key whose halves are equal (FIPS 140-3 IG C.I: with Key1 = Key2
 *     a chosen-ciphertext attack recovers plaintext);
 *   - a unit over 2^20 blocks (SP 800-38E 4);
 *   - a unit that is not whole blocks.  The standard allows one, by
 *     ciphertext stealing; a disk's sectors are whole blocks, and what
 *     is not written here cannot be wrong.
 * AES-128 keys (32 bytes) are refused too: CNSA 2.0 has AES-256 alone.
 *
 * What XTS does not do is authenticate: a changed sector decrypts, to
 * 16 or more bytes of noise where it was changed.  Whoever uses it
 * says so to whoever relies on it.
 *
 * Constant time: T is made from the key, so the multiplication takes
 * no branch on it; the rest is aes.c's and the instructions'.
 */
#include "os.h"
#include <libsec.h>

enum
{
	XTSset=	0x58545321U,
	Chunk=	32,	/* blocks made ready at a time */
};

int
setupAESXTSstate(AESXTSstate *s, uchar *key, int keylen)
{
	int i, d;

	memset(s, 0, sizeof(*s));
	if(key == nil || keylen != AESXTSkeylen)
		return -1;
	d = 0;
	for(i = 0; i < AESXTSkeylen/2; i++)
		d |= key[i] ^ key[AESXTSkeylen/2 + i];
	if(d == 0)
		return -1;
	setupAESstate(&s->data, key, AESXTSkeylen/2, nil);
	setupAESstate(&s->tweak, key + AESXTSkeylen/2, AESXTSkeylen/2, nil);
	if(s->data.setup != AESset || s->tweak.setup != AESset){
		secureZero(s, sizeof(*s));
		return -1;
	}
	s->setup = XTSset;
	return 0;
}

/* t = t*x, t as two 64-bit halves, the low one first */
static void
timesx(u64int *t)
{
	u64int carry;

	carry = t[1] >> 63;
	t[1] = t[1]<<1 | t[0]>>63;
	t[0] = t[0]<<1 ^ (0x87 & (0 - carry));
}

static void
put64(uchar *p, u64int v)
{
	int i;

	for(i = 0; i < 8; i++)
		p[i] = v >> (8*i);
}

/* p ^= q, n a multiple of 8: by words, whatever p's alignment */
static void
xorinto(uchar *p, const uchar *q, ulong n)
{
	u64int a, b;

	for(; n >= 8; n -= 8, p += 8, q += 8){
		memmove(&a, p, 8);
		memmove(&b, q, 8);
		a ^= b;
		memmove(p, &a, 8);
	}
}

static int
xts(AESXTSstate *s, uvlong unit, uchar *p, ulong n, int dec)
{
	uchar tw[Chunk*AESbsize], t0[AESbsize];
	u64int t[2];
	ulong nb, m, i;

	if(s == nil || s->setup != XTSset || n == 0 || n % AESbsize != 0 || n > AESXTSmaxunit){
		if(p != nil && n > 0 && n <= AESXTSmaxunit)
			memset(p, 0, n);	/* never the data as it was */
		return -1;
	}
	memset(t0, 0, sizeof t0);
	put64(t0, unit);
	aesEncryptBlock(&s->tweak, t0, t0);
	t[0] = t[1] = 0;
	for(i = 0; i < 8; i++){
		t[0] |= (u64int)t0[i] << (8*i);
		t[1] |= (u64int)t0[8+i] << (8*i);
	}
	for(nb = n/AESbsize; nb > 0; nb -= m){
		m = nb > Chunk ? Chunk : nb;
		for(i = 0; i < m; i++){
			put64(tw + AESbsize*i, t[0]);
			put64(tw + AESbsize*i + 8, t[1]);
			timesx(t);
		}
		xorinto(p, tw, m*AESbsize);
		if(dec)
			aesECBdecrypt(p, m, &s->data);
		else
			aesECBencrypt(p, m, &s->data);
		xorinto(p, tw, m*AESbsize);
		p += m*AESbsize;
	}
	secureZero(tw, sizeof tw);
	secureZero(t0, sizeof t0);
	secureZero(t, sizeof t);
	return 0;
}

int
aesXTSencrypt(AESXTSstate *s, uvlong unit, uchar *p, ulong n)
{
	return xts(s, unit, p, n, 0);
}

int
aesXTSdecrypt(AESXTSstate *s, uvlong unit, uchar *p, ulong n)
{
	return xts(s, unit, p, n, 1);
}
