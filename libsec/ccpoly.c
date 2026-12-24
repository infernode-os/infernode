/*
 * ChaCha20-Poly1305 AEAD construction (RFC 8439, Section 2.8).
 *
 * Combines ChaCha20 encryption with Poly1305 authentication.
 * The Poly1305 one-time key is derived from the first ChaCha20 block.
 */
#include "os.h"
#include <libsec.h>
#include <dit.h>

static void
put64le(uchar *p, u64int v)
{
	p[0] = v; p[1] = v>>8; p[2] = v>>16; p[3] = v>>24;
	p[4] = v>>32; p[5] = v>>40; p[6] = v>>48; p[7] = v>>56;
}

/*
 * Generate the Poly1305 one-time key by encrypting 32 zero bytes
 * with ChaCha20 using counter = 0.
 */
static void
ccpoly_otk(uchar otk[32], uchar key[32], uchar nonce[12])
{
	ChaChastate s;

	/* into otk itself: a copy of the key was left in a local here */
	setupChaChastate(&s, key, 32, nonce, 12, 20);
	memset(otk, 0, 32);
	chacha_encrypt(otk, 32, &s);
	secureZero(&s, sizeof(s));
}

/*
 * Poly1305 MAC over (AAD || pad || ciphertext || pad || lengths).
 * Padding to 16-byte boundary between sections.
 */
static void
ccpoly_mac(uchar tag[16], uchar *aad, int naad, uchar *ct, int nct, uchar otk[32])
{
	Poly1305state ps;
	uchar zeros[16];
	uchar lenblock[16];
	int padlen;

	memset(zeros, 0, sizeof(zeros));
	setupPoly1305(&ps, otk);

	/* AAD */
	if(naad > 0)
		poly1305_update(&ps, aad, naad);
	padlen = (16 - (naad & 15)) & 15;
	if(padlen > 0)
		poly1305_update(&ps, zeros, padlen);

	/* ciphertext */
	if(nct > 0)
		poly1305_update(&ps, ct, nct);
	padlen = (16 - (nct & 15)) & 15;
	if(padlen > 0)
		poly1305_update(&ps, zeros, padlen);

	/* lengths as 64-bit little-endian */
	put64le(lenblock, naad);
	put64le(lenblock+8, nct);
	poly1305_update(&ps, lenblock, 16);

	poly1305_finish(tag, &ps);
	secureZero(&ps, sizeof(ps));
}

/*
 * Encrypt dat in place and produce authentication tag.
 */
static void
encrypt_work(uchar *dat, int ndat, uchar *aad, int naad,
	uchar tag[16], uchar key[32], uchar nonce[12])
{
	ChaChastate s;
	uchar otk[32];

	/* generate one-time Poly1305 key (counter 0) */
	ccpoly_otk(otk, key, nonce);

	/* encrypt with ChaCha20 starting at counter 1 */
	setupChaChastate(&s, key, 32, nonce, 12, 20);
	chacha_setctr(&s, 1);
	chacha_encrypt(dat, ndat, &s);

	/* compute authentication tag */
	ccpoly_mac(tag, aad, naad, dat, ndat, otk);

	secureZero(&s, sizeof(s));
	secureZero(otk, sizeof(otk));
}

/*
 * Verify tag, then decrypt dat in place.
 * Returns 0 on success, -1 on authentication failure.
 */
static int
decrypt_work(uchar *dat, int ndat, uchar *aad, int naad,
	uchar tag[16], uchar key[32], uchar nonce[12])
{
	ChaChastate s;
	uchar otk[32];
	uchar computed[16];
	int i, diff;

	/* generate one-time Poly1305 key */
	ccpoly_otk(otk, key, nonce);

	/* verify tag before decrypting */
	ccpoly_mac(computed, aad, naad, dat, ndat, otk);

	diff = 0;
	for(i = 0; i < 16; i++)
		diff |= computed[i] ^ tag[i];
	if(diff != 0){
		/*
		 * the one-time key, and the tag that would have opened
		 * this text: a refusal left both on the stack
		 */
		secureZero(otk, sizeof(otk));
		secureZero(computed, sizeof(computed));
		return -1;
	}

	/* decrypt with ChaCha20 starting at counter 1 */
	setupChaChastate(&s, key, 32, nonce, 12, 20);
	chacha_setctr(&s, 1);
	chacha_encrypt(dat, ndat, &s);

	secureZero(&s, sizeof(s));
	secureZero(otk, sizeof(otk));
	secureZero(computed, sizeof(computed));

	return 0;
}

/*
 * The workers are called through volatile pointers, to have frames of
 * their own, and the stack they and what they call used is cleared
 * after them (secureStackClear, securezero.c): the registers a
 * function saves on entry are its caller's, and held the difference
 * of the tags.
 */
enum { Ccpolystack = 1024 };

void
ccpoly_encrypt(uchar *dat, int ndat, uchar *aad, int naad,
	uchar tag[16], uchar key[32], uchar nonce[12])
{
	DITON;
	void (*volatile f)(uchar*, int, uchar*, int, uchar*, uchar*, uchar*) = encrypt_work;

	f(dat, ndat, aad, naad, tag, key, nonce);
	secureStackClear(Ccpolystack);
}

int
ccpoly_decrypt(uchar *dat, int ndat, uchar *aad, int naad,
	uchar tag[16], uchar key[32], uchar nonce[12])
{
	DITON;
	int (*volatile f)(uchar*, int, uchar*, int, uchar*, uchar*, uchar*) = decrypt_work;
	int r;

	r = f(dat, ndat, aad, naad, tag, key, nonce);
	secureStackClear(Ccpolystack);
	return r;
}
